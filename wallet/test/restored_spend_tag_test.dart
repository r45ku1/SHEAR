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

import 'support/scanned_book.dart';
import 'support/sealed_book.dart';

/// The pool double: the live set of [SealedNotePool], with the chain's spend
/// tags as the test sets them.
class _TagPool extends SealedNotePool {
  List<String> chainTags = const [];

  @override
  Future<Map<String, dynamic>> fluxset({String? since}) async => servedFluxset(spendTags: chainTags);
}

String _hex(Object? b) => (b as List<int>).map((e) => e.toRadixString(16).padLeft(2, '0')).join();

/// R01b e2e (8 Dec 2026, at 85392411 and fa744e7d): a wallet restored from its
/// seed kept its claim reward unspent after the live wallet's merge spent it,
/// so the restored Spendable was higher than the live one (C-519). An output
/// keyed in the R98 form (an admit key under a role base and an rEph) was
/// stamped with a tag derived without its admitPub and rEph: the base-form
/// tag, which no spend of that note ever posts. The chain's tag never matched
/// the stamp, so the note never read as spent. The same held for every merge
/// output a restore found.
void main() {
  test('a restored claim reward and change note read as spent when the chain spends them', () async {
    expect(Fs1Native.tryLoad(), isNotNull, reason: 'the FS-1 prover must load');
    final id = createIdentity();
    final seed = hexToBytes(id.seedHex);
    // The claim reward, as a seed-only scan finds it (claim_reward_restore_scan_test).
    final portal = portalsFromSeed(seed, 1).single;
    final portalDest = encodeDestAddress(portal['dest20'] as Uint8List);
    final reserve = ShearReserve();
    reserve.applyRemotePortal(portalDest, {'epochStartMs': 1, 'currentEpoch': 1});
    expect(reserve.deposit(dest: portalDest, nanos: kPiSheNanos, nowMs: 1), isNull);
    final input = vaultRewardProveInput(magic: kBookMagic, reserve: reserve, dest: portalDest, payout: id.address, seed: seed);
    final proof = proveVaultLockRewardWire(input!);
    final rn = Map<String, dynamic>.from(proof['note'] as Map);
    final rewardOut = attachAdmitPub(<String, dynamic>{
      'kind': 'reward-claim',
      'commit': rn['commit'],
      'noteCommit': rn['noteCommit'],
      'amtCt': rn['amtCt'],
      'dest20': rn['dest20'],
      'rangeProof': rn['rangeProof'],
      if (rn['rEph'] != null) 'rEph': rn['rEph'],
      if (rn['rCt'] != null) 'rCt': rn['rCt'],
      if (rn['admitPub'] != null) 'admitPub': rn['admitPub'],
    });
    const at = 250;
    final rows = wireScanRows([
      <String, dynamic>{
        'kind': 'reward-claim',
        'id': 'claim-${proof['nullifier']}',
        'nullifier': proof['nullifier'],
        'rootEpoch': proof['rootEpoch'],
        'earnEpoch': proof['earnEpoch'],
        'vout': [rewardOut],
      },
    ], height: at, blockHash: Uint8List(32));
    final found = (scanSealedVouts({
      'vouts': rows,
      'dest': id.address,
      'dests': [id.address],
      'spendSeed': seed,
    })['notes'] as List)
        .cast<Map>();
    expect(found, hasLength(1), reason: 'the seed-only scan found the reward');
    final reward = Map<String, dynamic>.from(found.single);
    expect(reward['rEph'], isNotNull, reason: 'the reward is keyed in the R98 form');

    final pool = _TagPool();
    final ledger = ShearLedger(pool: pool)..bindIdentity(id);
    pool.follow = ledger;
    ledger.spendSeed = seed;
    final from = ledger.allocateReceiveDest(id.address, paymentCode: id.paymentCode);
    // A merge output, as a restore holds it: under the change role base, and
    // with no one-time seed of its own on the row.
    final change = hiddenChangeNote(
      700000000,
      hash20FromAddress(from)!,
      spendSeed: seed,
      admitBase: admitPub(admitBaseScalarAt(seed, kAdmitIndexChange)),
    )!;
    final changeRow = <String, dynamic>{
      ...change,
      'address': from,
      'dest': from,
      'kind': 'send',
      'nanos': 700000000,
      'verified': true,
      'height': at,
    };
    expect(changeRow['rEph'], isNotNull, reason: 'the change output is keyed in the R98 form');
    for (final n in [reward, changeRow]) {
      ledger.rememberNote(n);
      pool.addLive(n, at);
    }
    final deep = at + ShearLedger.spendableConfirmations;
    final ready = fs1ReadyHeight(at)! - 1;
    final tip = (deep > ready ? deep : ready) + 1;
    ledger.noteLiveHeight(tip);
    ledger.settleTo(tip);
    ledger.scanToTip();

    // The tags a spend of each note posts: the tag of the key that reproduces
    // its admitPub (an FS-1 spend proves that key).
    final want = <String, String>{};
    for (final n in [reward, changeRow]) {
      final tag = spendTagHexOfReference(seed, Map<String, dynamic>.from(n));
      expect(tag, isNotNull, reason: '${n['kind']}: this seed owns the note');
      want[_hex(n['commit'])] = tag!;
    }

    // Control: a follow with no spend on chain leaves both notes unspent.
    await ledger.syncCreditsNanos(id.address, paymentCode: id.paymentCode);
    Map<String, dynamic> held(String commit) => ledger.notes.firstWhere((x) => _hex(x['commit']) == commit);
    for (final c in want.keys) {
      expect(held(c)['spent'], isNot(true), reason: 'nothing spent it yet');
    }

    // The chain spends both (the live wallet's merge): the restored book follows.
    pool.chainTags = want.values.toList();
    await ledger.syncCreditsNanos(id.address, paymentCode: id.paymentCode);
    for (final c in want.keys) {
      expect(held(c)['spent'], isTrue, reason: '${held(c)['kind']}: the chain spent it');
      expect(held(c)['spendTag'], want[c], reason: '${held(c)['kind']}: stamped with the tag its spend posts');
    }
  }, timeout: const Timeout(Duration(minutes: 5)));
}
