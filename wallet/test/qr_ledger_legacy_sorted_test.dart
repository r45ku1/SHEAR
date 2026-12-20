// A wallet file an earlier wallet wrote, read by this one, and a chain that then turns back
// (C-1193). The earlier wallet wrote the claim nullifiers it had seen sorted, in the ledger's
// state and in every state to go back to; this one keeps them in the chain's order and a light
// state to go back to holds only how many there were. So after such a file is read: a state it
// held is kept light only when it is exactly the first part of the ledger's list, and otherwise
// stays whole; and every light state made afterwards counts all of the file's nullifiers, which
// stand first in the ledger's list whatever their order. Going back to any kept state, at any
// depth, must leave exactly the claim nullifiers of that block, and the same Claimable as a
// wallet that read the chain from its first block.
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/qr/qr_block.dart';
import 'package:shear_wallet/qr/qr_claim_tx.dart';
import 'package:shear_wallet/qr/qr_keys.dart';
import 'package:shear_wallet/qr/qr_networks.dart';
import 'package:shear_wallet/qr/qr_note_seal.dart';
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

void _add(QrWalletLedger ledger, List<Object?> items, List<Map<String, Object>> credits, List<Uint8List> noteCms) {
  final empty = qrH('emptyLeaf', const <Uint8List>[]);
  final proofRoot = empty;
  final roots = qrTierRoots(items, null, proofRoot);
  final leaves = <Uint8List>[
    for (final credit in credits) qrClaimLeaf(credit['commitment'] as Uint8List, BigInt.from(credit['amount'] as int)),
  ];
  final template = <String, Object>{
    'coreRoot': roots.core,
    'deliveryRoot': roots.delivery,
    'proofRoot': roots.proof,
    'noteRoot': ledger.tree.rootWith(noteCms),
    'claimRoot': ledger.claimTree.rootWith(leaves),
    'lockRoot': QrNoteTree().root(),
    'dagRoot': empty,
    'nextRoot': empty,
    'seatRoot': empty,
    'items': BigInt.from(items.length),
    'nullifiers': BigInt.zero,
    'claimNullifiers': BigInt.from(items.whereType<Map>().where((item) => item['kind'] == qrKindClaim).length * qrClaimSlots),
    'bytes': BigInt.zero,
  };
  final coinbase = <String, Object>{'commitment': Uint8List(qrDigestLen), 'tier': 0, 'feeBps': 0};
  final served = <String, Object>{
    'coinbase': coinbase,
    'template': template,
    'body': <String, Object>{'items': items, 'proofRoot': proofRoot},
    'credits': credits,
  };
  final got = ledger.addBlock(ledger.height + 1, _header(qrBodyRootFrom(template, qrCoinbaseDigest(coinbase))), served);
  expect(got.ok, isTrue, reason: 'block ${ledger.height + 1} ${got.reason}');
}

void main() {
  final keys = QrWalletKeys.fromSeed(Uint8List(32)..[0] = 4);
  final cks = qrClaimKeySecret(keys.sk);
  final book = QrNetwork.regtest(genesisTimeMs: BigInt.from(1797574232000)).book;
  // Six shares of this wallet, all credited at block 8, one claimed at each of these blocks.
  const claimAt = [17, 19, 22, 27, 33, 37];
  const tip = 40;
  // The blocks a wallet keeps a state to go back to at.
  const keptAt = [16, 24, 32, 40];
  final secrets = [for (var i = 0; i < claimAt.length; i++) Uint8List(32)..[0] = 9 + i];
  final owns = [for (final s in secrets) qrShareCommit(qrClaimKeyTag(cks), s)];
  int amount(int k) => 50 + k;
  final shareLines = [
    for (var k = 0; k < secrets.length; k++)
      '${jsonEncode({'s': _hex(secrets[k]), 'commitment': _hex(owns[k]), 'tier': 0, 'id': _hex(Uint8List(48)), 'height': 1})}\n',
  ].join();

  Uint8List other(int chain, int height, int i) => Uint8List(48)
    ..[0] = chain
    ..[1] = height >> 8
    ..[2] = height & 255
    ..[3] = i
    ..[47] = 1;

  // The blocks above the ledger's own up to `to`, of chain `chain`. Chain 2 claims the shares in
  // another order, so two chains differ in which share each claim block collects.
  void read(QrWalletLedger ledger, int to, {int chain = 1}) {
    final addr = keys.address(0);
    final blind = Uint8List(32)..[0] = 5;
    while (ledger.height < to) {
      final height = ledger.height + 1;
      final credits = <Map<String, Object>>[
        for (var i = 0; i < 3; i++) {'amount': 7 + i, 'commitment': other(chain, height, i)},
        if (height == 8)
          for (var k = 0; k < owns.length; k++) {'amount': amount(k), 'commitment': owns[k]},
      ];
      final n = claimAt.indexOf(height);
      if (n < 0) {
        _add(ledger, <Object?>[], credits, <Uint8List>[]);
        continue;
      }
      // The share this block claims: the next one this ledger's chain has not collected.
      final open = ledger.claimableShares.map((s) => owns.indexWhere((o) => _hex(o) == _hex(s.commitment))).toList();
      expect(open, isNotEmpty, reason: 'block $height has a share left to claim');
      final k = chain == 1 ? open.first : open.last;
      final to0 = qrDeliveryKeys(keys.seed, 0);
      final ct = qrSealNote(xPublic: to0.xPublic, hqcPublic: to0.hqcPublic, value: BigInt.from(amount(k)), asset: qrSheAsset, d: addr.d, r: blind);
      to0.wipe();
      final claim = qrBuildOpenClaim(
        anchor: Uint8List.fromList(ledger.claimTree.root()),
        shares: [QrClaimShare(cks: cks, secret: secrets[k], amount: BigInt.from(amount(k)))],
        addr: addr.addr,
        asset: qrSheAsset,
        fee: BigInt.zero,
        r: blind,
        ct: ct,
        book: book,
      );
      _add(ledger, <Object?>[
        {'kind': qrKindClaim, 'core': claim.core, 'cts': <Uint8List>[claim.ct]},
      ], credits, <Uint8List>[claim.cm]);
    }
  }

  QrWalletLedger fresh() => QrWalletLedger(keys: keys, codes: QrPrivateCodes.fresh(birth: 1))..importMinedShares(shareLines);
  QrWalletLedger chainTo(int h) {
    final l = fresh();
    read(l, h);
    return l;
  }

  // The chain that leaves chain 1 after block `fork` and runs to the tip.
  QrWalletLedger branchFrom(int fork) {
    final l = chainTo(fork);
    read(l, tip, chain: 2);
    return l;
  }

  Map<String, dynamic> form(QrWalletLedger l) => jsonDecode(jsonEncode(l.snapshot().toJson())) as Map<String, dynamic>;
  List<String> seenOf(Map<String, dynamic> j) => (j['claimNullifiers'] as List).cast<String>();
  // What the earlier wallet wrote for a ledger state: the same, with its claim nullifiers sorted.
  Map<String, dynamic> legacy(QrWalletLedger l) {
    final j = form(l);
    j['claimNullifiers'] = seenOf(j)..sort();
    return j;
  }

  // The same ledger: every field of the whole state, the claim nullifiers as a set (an earlier
  // wallet's file gives them another order), and what the wallet shows as Claimable.
  void same(QrWalletLedger got, QrWalletLedger want, String why) {
    final a = form(got), b = form(want);
    final sa = seenOf(a), sb = seenOf(b);
    a.remove('claimNullifiers');
    b.remove('claimNullifiers');
    expect(sa.length, sb.length, reason: '$why: how many claim nullifiers');
    expect(sa.toSet().length, sa.length, reason: '$why: one of each');
    expect(sa.toSet(), sb.toSet(), reason: '$why: which claim nullifiers');
    expect(jsonEncode(a), jsonEncode(b), reason: '$why: the rest of the state');
    expect(got.claimable, want.claimable, reason: '$why: Claimable');
    expect([for (final s in got.claimableShares) _hex(s.commitment)], [for (final s in want.claimableShares) _hex(s.commitment)], reason: '$why: the claimable shares');
  }

  test('the chain reveals claim nullifiers in an order that is not the sorted one', () {
    final all = seenOf(form(chainTo(tip)));
    expect(all.length, claimAt.length * qrClaimSlots);
    expect(all, isNot(equals(List.of(all)..sort())));
    // And at block 30 the state of block 24 is not the first part of the sorted list: an earlier
    // wallet's file does hold a state this wallet must keep whole.
    final at30 = seenOf(legacy(chainTo(30))), at24 = seenOf(form(chainTo(24))).toSet();
    expect(at30.take(at24.length).toSet(), isNot(equals(at24)));
    // Claimable falls with every claim, so a wrong set of nullifiers shows in it.
    expect(chainTo(16).claimable, BigInt.from([for (var k = 0; k < owns.length; k++) amount(k)].reduce((a, b) => a + b)));
    expect(chainTo(tip).claimable, BigInt.zero);
    // The branch collects the same shares in another order: half way it has seen other nullifiers.
    final onBranch = chainTo(24)..let((l) => read(l, 30, chain: 2));
    expect(seenOf(form(onBranch)).toSet(), isNot(equals(seenOf(form(chainTo(30))).toSet())));
    expect(branchFrom(24).claimable, BigInt.zero);
  });

  // The earlier wallet stopped at `stopAt`. This wallet reads its file, reads on to the tip
  // (keeping light states), writes its own file and reads it back if `reload`, then goes back to
  // each kept state, deepest last, and from each reads a branch that leaves there.
  void run(int stopAt, {required bool reload}) {
    final file = legacy(chainTo(stopAt));
    final fileKept = {for (final h in keptAt) if (h <= stopAt) h: legacy(chainTo(h))};

    var wallet = QrWalletLedger(keys: keys, codes: QrPrivateCodes.fresh(birth: 1))..restore(QrLedgerSnapshot.fromJson(file, keys));
    var kept = <int, QrLedgerSnapshot>{};
    for (final e in fileKept.entries) {
      final state = wallet.lightenOwn(QrLedgerSnapshot.fromJson(e.value, keys));
      expect(wallet.holds(state), isTrue, reason: 'stopped at $stopAt: the state at ${e.key}');
      kept[e.key] = state;
    }
    for (final h in keptAt) {
      if (h <= stopAt) continue;
      read(wallet, h);
      kept[h] = wallet.snapshot(light: true);
    }
    read(wallet, tip);
    same(wallet, chainTo(tip), 'stopped at $stopAt, read to the tip');

    if (reload) {
      // This wallet's own file, and back.
      final own = jsonDecode(jsonEncode(wallet.snapshot().toJson()));
      final ownKept = {for (final e in kept.entries) e.key: jsonDecode(jsonEncode(e.value.toJson()))};
      wallet = QrWalletLedger(keys: keys, codes: QrPrivateCodes.fresh(birth: 1))..restore(QrLedgerSnapshot.fromJson(own, keys));
      kept = {for (final e in ownKept.entries) e.key: wallet.lightenOwn(QrLedgerSnapshot.fromJson(e.value, keys))};
      same(wallet, chainTo(tip), 'stopped at $stopAt, written and read again');
    }

    for (final h in kept.keys.toList()..sort((a, b) => b.compareTo(a))) {
      final why = 'stopped at $stopAt${reload ? ', reloaded' : ''}, back to $h';
      expect(wallet.holds(kept[h]!), isTrue, reason: why);
      wallet.restore(kept[h]!);
      same(wallet, chainTo(h), why);
      if (h == tip) continue;
      // The branch that leaves there, to its tip; a later round goes back below it again.
      read(wallet, tip, chain: 2);
      same(wallet, branchFrom(h), '$why, then the branch');
    }
  }

  for (final stopAt in const [16, 18, 20, 23, 24, 30, 32, 34, 38, 40]) {
    test('an earlier wallet\'s file from block $stopAt: going back leaves exactly that block\'s claim nullifiers', () {
      run(stopAt, reload: false);
    });
    test('an earlier wallet\'s file from block $stopAt, written by this wallet and read again: the same', () {
      run(stopAt, reload: true);
    });
  }
}

extension<T> on T {
  void let(void Function(T it) f) => f(this);
}
