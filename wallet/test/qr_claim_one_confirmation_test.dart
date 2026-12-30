// A share is claimable one block after it is credited (Owner rulings C-1254, C-1256; the chain's
// rule is crypto/qr/ledger.js freshHeights and claimAnchorKnown): a claim in block H may name the
// claim-tree root that any of the last 73 blocks left, from H - 1 on. So the wallet takes the
// claim tree as the last block it read left it: a share credited in the tip block is Claimable at
// once, and a claim built then proves its shares under that root. The note a claim makes is
// spent as any note is, under the note-tree anchor rule (9 to 73 blocks back, a multiple of 8):
// Spendable, Pending and Anchoring do not move here.
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/qr/qr_block.dart';
import 'package:shear_wallet/qr/qr_claim_build.dart';
import 'package:shear_wallet/qr/qr_keys.dart';
import 'package:shear_wallet/qr/qr_networks.dart';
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
void _add(QrWalletLedger ledger, [List<Map<String, Object>> credits = const []]) {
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

// A wallet that has read the shares file of `n` shares: their commitments.
List<Uint8List> _shares(QrWalletLedger ledger, int n) {
  final tag = qrClaimKeyTag(qrClaimKeySecret(ledger.keys.sk));
  final out = <Uint8List>[];
  final lines = StringBuffer();
  for (var i = 0; i < n; i++) {
    final secret = Uint8List(32)
      ..[0] = i + 1
      ..[1] = 0x5a;
    final commitment = qrShareCommit(tag, secret);
    out.add(commitment);
    lines.writeln(jsonEncode({'s': _hex(secret), 'commitment': _hex(commitment)}));
  }
  ledger.importMinedShares(lines.toString());
  return out;
}

Uint8List _other(int i) => Uint8List(48)
  ..[0] = 0xee
  ..[1] = i;

QrWalletLedger _wallet(int seed) => QrWalletLedger(keys: QrWalletKeys.fromSeed(Uint8List(32)..[0] = seed), codes: QrPrivateCodes.fresh(birth: 1));

void main() {
  final skip = Platform.environment['SHEAR_QR_WALLET_LIB'] == null ? 'needs the wallet native library (SHEAR_QR_WALLET_LIB)' : null;
  final book = QrNetwork.regtest(genesisTimeMs: BigInt.from(1797574232000)).book;

  test('a share credited in the block just read is Claimable at once, with no anchor to wait for', () {
    final ledger = _wallet(21);
    final cms = _shares(ledger, 2);
    _add(ledger);
    // Block 2 credits the wallet's first share, after another miner's.
    _add(ledger, [
      {'amount': 7, 'commitment': _other(0)},
      {'amount': 100, 'commitment': cms[0]},
    ]);
    expect(qrNewestAnchor(ledger.height + 1), isNull, reason: 'control: no note anchor is allowed yet');
    expect(ledger.claimable, BigInt.from(100), reason: 'claimable one block on');
    expect([for (final s in ledger.claimableShares) s.position], [1]);
    expect([for (final s in ledger.claimableShares) s.height], [2]);
    // Later, with note anchors on the 8-block step: block 21 credits the second share. The newest
    // note anchor block 22 may use is block 8, which does not hold it.
    while (ledger.height < 20) {
      _add(ledger);
    }
    _add(ledger, [
      {'amount': 200, 'commitment': cms[1]},
    ]);
    expect(ledger.height, 21);
    expect(qrNewestAnchor(22), 8, reason: 'control: the note anchor rule');
    expect(ledger.claimable, BigInt.from(300));
    expect([for (final s in ledger.claimableShares) s.position], [1, 2]);
    expect([for (final s in ledger.claimableShares) s.height], [2, 21]);
    expect(ledger.claimDue(), isNull, reason: 'the claim rule still waits for a full set or the age cap');
    // No note of the wallet's is on the chain: Spendable, Pending and Anchoring stay at zero.
    expect(ledger.spendable, BigInt.zero);
    expect(ledger.pending, BigInt.zero);
    expect(ledger.anchoring, BigInt.zero);
  });

  test('claimAnchorPaths is the claim tree as the last block left it: its size, its root, and paths that reach it', () {
    final ledger = _wallet(22);
    final cms = _shares(ledger, 3);
    for (var i = 0; i < 10; i++) {
      _add(ledger, [
        {'amount': 7, 'commitment': _other(i)},
      ]);
    }
    // Block 11 credits three of the wallet's shares, with another miner's between them.
    _add(ledger, [
      {'amount': 101, 'commitment': cms[0]},
      {'amount': 7, 'commitment': _other(99)},
      {'amount': 102, 'commitment': cms[1]},
      {'amount': 103, 'commitment': cms[2]},
    ]);
    expect(ledger.claimTree.size, 14);
    final want = [10, 12, 13];
    expect([for (final s in ledger.claimableShares) s.position], want);
    final under = ledger.claimAnchorPaths(want)!;
    expect(under.size, ledger.claimTree.size);
    expect(qrHexOf(under.root), qrHexOf(ledger.claimTree.root()));
    final amounts = {10: 101, 12: 102, 13: 103};
    final byPos = {10: cms[0], 12: cms[1], 13: cms[2]};
    for (final p in want) {
      final leaf = qrClaimLeaf(byPos[p]!, BigInt.from(amounts[p]!));
      expect(qrHexOf(qrPathRoot(leaf, p, under.paths[p]!)), qrHexOf(under.root), reason: 'the path of $p reaches the root');
    }
    // A place the tree does not hold is refused.
    expect(() => ledger.claimAnchorPaths([ledger.claimTree.size]), throwsA(isA<QrError>().having((e) => e.reason, 'reason', 'qr_tree_index')));
  });

  // J5 of the 11.3.3 report: the claim list made text of every credit of the chain at every change.
  test('the claim list looks closely at the credits that can be its own alone, and takes only its own', () {
    final ledger = _wallet(24);
    final cms = _shares(ledger, 2);
    // Another miner's credit that begins as one of the wallet's does, and differs in its last byte.
    final alike = Uint8List.fromList(cms[1])..[qrDigestLen - 1] ^= 1;
    _add(ledger, [
      for (var i = 0; i < 200; i++) {'amount': 7, 'commitment': _other(i)},
      {'amount': 101, 'commitment': cms[0]},
      {'amount': 9, 'commitment': alike},
      {'amount': 102, 'commitment': cms[1]},
    ]);
    ledger.claimableShares;
    final before = QrWalletLedger.debugClaimTexts;
    _add(ledger);
    expect([for (final s in ledger.claimableShares) (s.position, '${s.amount}')], [(200, '101'), (202, '102')]);
    expect(QrWalletLedger.debugClaimTexts - before, 3, reason: 'its own two and the one that begins as one of them');
  });

  // J4 of the 11.3.3 report: every claim made the whole claim tree again, from the first credit of the chain.
  test('the paths of a claim are those of the whole tree at every size, and cost their own part of it alone', () {
    final ledger = _wallet(25);
    final leaves = <Uint8List>[];
    var made = 0;
    void block(int n) {
      final credits = [for (var i = 0; i < n; i++) <String, Object>{'amount': 7 + made + i, 'commitment': _other(made + i)..[2] = (made + i) >> 8}];
      made += n;
      _add(ledger, credits);
      leaves.addAll([for (final c in credits) qrClaimLeaf(c['commitment'] as Uint8List, BigInt.from(c['amount'] as int))]);
    }

    void same() {
      final size = leaves.length;
      final want = {0, size ~/ 3, size ~/ 2, size - 2, size - 1, if (size > 64) ...[63, 64]};
      final under = ledger.claimAnchorPaths(want)!;
      expect(qrHexOf(under.root), qrHexOf(qrTreeRootAt(leaves, size)));
      for (final p in want) {
        expect(under.paths[p]!.map(qrHexOf), qrTreePathAt(leaves, p, size).map(qrHexOf), reason: 'the path of $p of $size');
      }
    }

    for (final n in [5, 58, 1, 1, 63, 64, 200, 7, 121]) {
      block(n);
      same();
    }
    // Back over a finished run, and other credits in its place.
    final at = ledger.snapshot(light: true), then = leaves.length;
    final whole = ledger.snapshot();
    block(150);
    same();
    ledger.restore(at);
    leaves.length = then;
    same();
    made += 5000;
    block(190);
    same();
    ledger.restore(whole);
    leaves.length = then;
    same();

    // A kept node that is not the chain's: no path is given that the chain would refuse.
    final runs = ledger.debugClaimRuns, held = runs.size;
    expect(held, greaterThan(128));
    runs.cut(held - QrTreeRuns.leaves);
    runs.add([for (var i = 0; i < QrTreeRuns.leaves; i++) _other(900000 + i)]);
    expect(() => ledger.claimAnchorPaths([0]), throwsA(isA<QrError>().having((e) => e.reason, 'reason', 'qr_claim_tree')));
    runs.cut(held - QrTreeRuns.leaves);
    same();

    while (leaves.length < 3000) {
      block(100);
    }
    var before = debugQrTreeNodes;
    ledger.claimAnchorPaths([1500]);
    expect(debugQrTreeNodes - before, lessThan(64 + 3 * 40), reason: 'one share; the tree has ${leaves.length} leaves');
    before = debugQrTreeNodes;
    ledger.claimAnchorPaths([for (var i = 0; i < 26; i++) i * 110]);
    expect(debugQrTreeNodes - before, lessThan(26 * (64 + 3 * 40)), reason: 'the tree has ${leaves.length} leaves');
    expect(debugQrTreeNodes, greaterThan(before), reason: 'control: nodes are counted');
  });

  test('the manual claim right after the crediting block: three fresh shares, under the root that block left', () {
    final ledger = _wallet(23);
    final cms = _shares(ledger, 3);
    for (var i = 0; i < 11; i++) {
      _add(ledger);
    }
    _add(ledger, [
      for (var i = 0; i < 3; i++) {'amount': 100 + i, 'commitment': cms[i]},
    ]);
    expect(ledger.claimDue(), isNull, reason: 'control: the automatic rule would wait');
    final made = qrBuildClaim(ledger: ledger, fee: BigInt.from(10), book: book);
    expect([for (final s in made.claimed) s.position], [0, 1, 2]);
    expect(made.value, BigInt.from(100 + 101 + 102 - 10));
    expect(qrHexOf(made.anchor), qrHexOf(ledger.claimTree.root()), reason: 'the claim names the root block 12 left');
    expect(made.circuit['anchor'], List<int>.of(ledger.claimTree.root()));
  }, skip: skip);

  test('the tip block is replaced: the claim built on it named a root the new tip does not have, and the wallet builds again on the new tip with nothing stuck', () {
    final ledger = _wallet(24);
    final cms = _shares(ledger, 1);
    for (var i = 0; i < 9; i++) {
      _add(ledger);
    }
    // The state the wallet keeps for each block it reads, to go back to (QrWalletSync).
    final before = ledger.snapshot(light: true);
    _add(ledger, [
      {'amount': 100, 'commitment': cms[0]},
    ]);
    final first = qrBuildClaim(ledger: ledger, fee: BigInt.from(10), book: book);
    expect(qrHexOf(first.anchor), qrHexOf(ledger.claimTree.root()));
    // The chain goes over to a branch whose block 10 credits another miner first.
    ledger.restore(before);
    expect(ledger.claimable, BigInt.zero);
    _add(ledger, [
      {'amount': 7, 'commitment': _other(1)},
      {'amount': 100, 'commitment': cms[0]},
    ]);
    expect(ledger.claimable, BigInt.from(100), reason: 'the share is Claimable on the new tip at once');
    final again = qrBuildClaim(ledger: ledger, fee: BigInt.from(10), book: book);
    expect(again.claimed.single.position, 1);
    expect(qrHexOf(again.anchor), qrHexOf(ledger.claimTree.root()));
    expect(qrHexOf(again.anchor), isNot(qrHexOf(first.anchor)), reason: 'the first claim names a root this branch never had');
  }, skip: skip);
}
