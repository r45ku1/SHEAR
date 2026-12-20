// The wallet's claim rule: a wallet does not send a claim for every share it is credited. A full
// claim (every slot a real share) is due at once, in the block that credited the share filling
// its last slot; a smaller one once its oldest credited share has waited the age cap, 28 hours of
// blocks. There is no further wait. Nothing here builds, proves or sends a claim, and nothing
// changes Spendable or Claimable.
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/qr/qr_block.dart';
import 'package:shear_wallet/qr/qr_claim_rule.dart';
import 'package:shear_wallet/qr/qr_keys.dart';
import 'package:shear_wallet/qr/qr_private_codes.dart';
import 'package:shear_wallet/qr/qr_suite.dart';
import 'package:shear_wallet/qr/qr_tree.dart';
import 'package:shear_wallet/qr/qr_wallet_ledger.dart';

Uint8List _header(Uint8List bodyRoot) {
  final header = Uint8List(qrHeaderLen);
  ByteData.sublistView(header).setUint32(0, qrHeaderVersion, Endian.little);
  header.setRange(52, 100, bodyRoot);
  return header;
}

String _hex(List<int> bytes) => bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();

// One block with these credits and nothing else.
void _add(QrWalletLedger ledger, List<Map<String, Object>> credits) {
  final empty = qrH('emptyLeaf', const <Uint8List>[]);
  final roots = qrTierRoots(const <Object?>[], null, empty);
  final leaves = <Uint8List>[
    for (final credit in credits) qrClaimLeaf(credit['commitment'] as Uint8List, BigInt.from(credit['amount'] as int)),
  ];
  final template = <String, Object>{
    'coreRoot': roots.core,
    'deliveryRoot': roots.delivery,
    'proofRoot': roots.proof,
    'noteRoot': ledger.tree.rootWith(const <Uint8List>[]),
    'claimRoot': ledger.claimTree.rootWith(leaves),
    // The lock tree is empty: its root, as the chain names it.
    'lockRoot': QrNoteTree().root(),
    'dagRoot': empty,
    'nextRoot': empty,
    'seatRoot': empty,
    'items': BigInt.zero,
    'nullifiers': BigInt.zero,
    'claimNullifiers': BigInt.zero,
    'bytes': BigInt.zero,
  };
  final coinbase = <String, Object>{'commitment': Uint8List(qrDigestLen), 'tier': 0, 'feeBps': 0};
  final served = <String, Object>{
    'coinbase': coinbase,
    'template': template,
    'body': <String, Object>{'items': const <Object?>[], 'proofRoot': empty},
    'credits': credits,
  };
  final got = ledger.addBlock(ledger.height + 1, _header(qrBodyRootFrom(template, qrCoinbaseDigest(coinbase))), served);
  expect(got.ok, isTrue, reason: 'block ${ledger.height + 1} ${got.reason}');
}

QrClaimableShare _share(int position, int height) =>
    QrClaimableShare(commitment: Uint8List(48)..[0] = position & 0xff..[1] = position >> 8, amount: BigInt.from(100 + position), position: position, height: height);

void main() {
  test('the rule\'s numbers: a full claim is every slot, the age cap is 28 hours of blocks', () {
    expect(qrClaimSlots, 26);
    expect(qrBlocksADay, 960);
    expect(qrClaimAgeCapBlocks, 1120);
    // 90 s a block: 1,120 blocks are 28 hours.
    expect(qrClaimAgeCapBlocks * 90, 28 * 3600);
  });

  test('the wallet adds no wait of its own: no spread constant is left in the rule or the ledger', () {
    for (final path in ['lib/qr/qr_claim_rule.dart', 'lib/qr/qr_wallet_ledger.dart']) {
      final src = File(path).readAsStringSync();
      expect(src, isNot(contains('qrClaimSpreadBlocks')), reason: path);
      expect(src, isNot(contains('claimDelayBlocks')), reason: path);
      expect(src, isNot(contains('shear-claim-spacing')), reason: path);
    }
  });

  test('fewer shares than a claim holds, none old: the wallet waits, and sends no small claim', () {
    for (final n in [0, 1, 2, qrClaimSlots - 1]) {
      final held = [for (var i = 0; i < n; i++) _share(i, 10 + i)];
      // The oldest share is at block 10: one block short of the age cap.
      expect(qrClaimDue(held: held, height: 10 + qrClaimAgeCapBlocks - 1), isNull, reason: '$n shares');
    }
  });

  test('a full claim is due once every slot can hold a share: the oldest shares, in order, and no more', () {
    final held = [for (var i = 0; i < qrClaimSlots + 3; i++) _share(i, 100 + i)].reversed.toList();
    final due = qrClaimDue(held: held, height: 100 + qrClaimSlots - 1)!;
    expect(due.length, qrClaimSlots);
    expect([for (final s in due) s.position], [for (var i = 0; i < qrClaimSlots; i++) i]);
    // What is left is not a full claim and is not old: it waits.
    expect(qrClaimDue(held: held.where((s) => s.position >= qrClaimSlots).toList(), height: 100 + qrClaimSlots + qrClaimAgeCapBlocks - 1), isNull);
  });

  test('a share that has waited the age cap is claimed with whatever else is held', () {
    final held = [_share(4, 1000), _share(9, 1500), _share(11, 2000)];
    expect(qrClaimDue(held: held, height: 1000 + qrClaimAgeCapBlocks - 1), isNull);
    final due = qrClaimDue(held: held, height: 1000 + qrClaimAgeCapBlocks)!;
    expect([for (final s in due) s.position], [4, 9, 11]);
  });

  test('25 shares: not due at age 1,119 blocks, due at 1,120', () {
    final held = [for (var i = 0; i < qrClaimSlots - 1; i++) _share(i, 3000 + i)];
    expect(held.length, 25);
    expect(qrClaimDue(held: held, height: 3000 + 1119), isNull);
    final due = qrClaimDue(held: held, height: 3000 + 1120)!;
    expect([for (final s in due) s.position], [for (var i = 0; i < 25; i++) i]);
  });

  test('a full claim is due in the very block that credited the share filling its last slot, with no wait', () {
    final held = [for (var i = 0; i < qrClaimSlots; i++) _share(i, 200 + i)];
    final credited = 200 + qrClaimSlots - 1;
    expect(qrClaimDue(held: held, height: credited - 1), isNull, reason: 'the last slot is not filled before it is credited');
    final due = qrClaimDue(held: held, height: credited)!;
    expect([for (final s in due) s.position], [for (var i = 0; i < qrClaimSlots; i++) i]);
    expect(qrClaimDue(held: held, height: credited + 1), isNotNull);
  });

  test('a wallet\'s ledger: shares the anchor holds count toward a claim, in the order the chain credited them', () {
    final keys = QrWalletKeys.fromSeed(Uint8List(32)..[0] = 6);
    final ledger = QrWalletLedger(keys: keys, codes: QrPrivateCodes.fresh(birth: 1));
    final cks = qrClaimKeySecret(keys.sk);
    final tag = qrClaimKeyTag(cks);
    final commitments = <Uint8List>[];
    final lines = StringBuffer();
    for (var i = 0; i < qrClaimSlots; i++) {
      final secret = Uint8List(32)..[0] = i + 1;
      final commitment = qrShareCommit(tag, secret);
      commitments.add(commitment);
      lines.writeln(jsonEncode({'s': _hex(secret), 'commitment': _hex(commitment), 'tier': 0, 'id': _hex(Uint8List(48)), 'height': 1}));
    }
    ledger.importMinedShares(lines.toString());
    expect(ledger.claimableShares, isEmpty);
    expect(ledger.claimDue(), isNull);

    // One share a block, with another miner's share beside it, from block 1.
    for (var i = 0; i < qrClaimSlots; i++) {
      _add(ledger, [
        {'amount': 100 + i, 'commitment': commitments[i]},
        {'amount': 7, 'commitment': Uint8List(48)..[0] = 0xee..[1] = i},
      ]);
    }
    while (ledger.claimableShares.length < qrClaimSlots - 1) {
      _add(ledger, const <Map<String, Object>>[]);
    }
    // All but the newest are under the anchor: not a full claim yet.
    if (ledger.claimableShares.length == qrClaimSlots - 1) expect(ledger.claimDue(), isNull);
    while (ledger.claimableShares.length < qrClaimSlots) {
      _add(ledger, const <Map<String, Object>>[]);
    }
    final shares = ledger.claimableShares;
    expect([for (final s in shares) s.height], [for (var i = 0; i < qrClaimSlots; i++) i + 1]);
    expect([for (final s in shares) s.amount], [for (var i = 0; i < qrClaimSlots; i++) BigInt.from(100 + i)]);
    expect(shares.fold<BigInt>(BigInt.zero, (sum, s) => sum + s.amount), ledger.claimable, reason: 'the same shares Claimable counts');

    // No wait of the wallet's own: due in the block where the anchor first holds all 26.
    final spendable = ledger.spendable, claimable = ledger.claimable;
    expect(ledger.claimDue(), isNotNull, reason: 'a full claim is due at once');
    expect([for (final s in ledger.claimDue()!) s.position], [for (final s in shares) s.position]);
    // The same after a restore.
    final again = QrWalletLedger(keys: keys, codes: QrPrivateCodes.fresh(birth: 1));
    again.restore(QrLedgerSnapshot.fromJson(ledger.snapshot().toJson(), keys));
    expect([for (final s in again.claimDue()!) s.position], [for (final s in shares) s.position]);
    expect(ledger.spendable, spendable, reason: 'the rule changes no figure');
    expect(ledger.claimable, claimable);
  });

  test('going back to an earlier state of the chain keeps the shares the wallet was given since', () {
    // Lanes C-1161 item 1. A shares file is the user's, not the chain's: a reorg takes the
    // wallet back to a state saved before the file was read, and the secrets must not go with it.
    final keys = QrWalletKeys.fromSeed(Uint8List(32)..[0] = 6);
    final ledger = QrWalletLedger(keys: keys, codes: QrPrivateCodes.fresh(birth: 1));
    final tag = qrClaimKeyTag(qrClaimKeySecret(keys.sk));
    _add(ledger, const <Map<String, Object>>[]);
    final before = ledger.snapshot();

    final secret = Uint8List(32)..[0] = 9;
    final commitment = qrShareCommit(tag, secret);
    ledger.importMinedShares('${jsonEncode({'s': _hex(secret), 'commitment': _hex(commitment)})}\n');
    _add(ledger, [
      {'amount': 100, 'commitment': commitment},
    ]);
    expect(ledger.shareSecret(commitment), secret);

    // The chain turns: back to the state saved before the file was read.
    ledger.restore(before);
    expect(ledger.height, 1);
    expect(ledger.shareSecret(commitment), secret, reason: 'the share secret is still the wallet\'s');
    expect(ledger.snapshot().toJson().toString().contains(_hex(secret)), isTrue, reason: 'and still in what the wallet file keeps');

    // The other branch credits the same share: the wallet counts it without the file again.
    _add(ledger, [
      {'amount': 100, 'commitment': commitment},
    ]);
    while (ledger.claimableShares.isEmpty) {
      _add(ledger, const <Map<String, Object>>[]);
      expect(ledger.height, lessThan(60));
    }
    expect(ledger.claimableShares.single.amount, BigInt.from(100));
    expect(ledger.claimable, BigInt.from(100));
  });
}
