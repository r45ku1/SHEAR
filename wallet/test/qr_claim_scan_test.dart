// A claim moves Claimable into Spendable only when a block's scan-only body
// carries the claim note and a later anchor holds that note. The proof is not
// in the body a wallet scans. Nothing here sets the figure. A credited share is
// Claimable from the block that credits it: a claim may name the claim tree as
// the block before it left it (crypto/qr/ledger.js freshHeights).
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
    // The lock tree is empty: its root, as the chain names it.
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
  test('a scanned claim paints Spendable only after the anchor and drops Claimable', () {
    final keys = QrWalletKeys.fromSeed(Uint8List(32)..[0] = 4);
    final ledger = QrWalletLedger(keys: keys, codes: QrPrivateCodes.fresh(birth: 1));
    expect(ledger.spendable, BigInt.zero);
    expect(ledger.claimable, BigInt.zero);

    const amount = 50;
    final cks = qrClaimKeySecret(keys.sk);
    final secret = Uint8List(32)..[0] = 9;
    final commitment = qrShareCommit(qrClaimKeyTag(cks), secret);
    final line = jsonEncode({
      's': _hex(secret),
      'commitment': _hex(commitment),
      'tier': 0,
      'id': _hex(Uint8List(48)),
      'height': 1,
    });
    ledger.importMinedShares('$line\n');
    expect(jsonEncode(ledger.snapshot().toJson()).contains('"s"'), isFalse);

    final addr = keys.address(0);
    final blind = Uint8List(32)..[0] = 5;
    final to = qrDeliveryKeys(keys.seed, 0);
    final ct = qrSealNote(xPublic: to.xPublic, hqcPublic: to.hqcPublic, value: BigInt.from(amount), asset: qrSheAsset, d: addr.d, r: blind);
    to.wipe();
    final open = qrBuildOpenClaim(
      anchor: qrH('emptyLeaf', const <Uint8List>[]),
      shares: [QrClaimShare(cks: cks, secret: secret, amount: BigInt.from(amount))],
      addr: addr.addr,
      asset: qrSheAsset,
      fee: BigInt.zero,
      r: blind,
      ct: ct,
      book: QrNetwork.regtest(genesisTimeMs: BigInt.from(1797574232000)).book,
    );
    expect(open.proof, isNull);
    expect(open.value, BigInt.from(amount));

    for (var height = 1; height <= 32; height++) {
      if (height == 8) {
        _add(ledger, <Object?>[], [
          {'amount': amount, 'commitment': commitment},
        ], <Uint8List>[]);
      } else if (height == 17) {
        final anchor = Uint8List.fromList(ledger.claimTree.root());
        final anchored = qrBuildOpenClaim(
          anchor: anchor,
          shares: [QrClaimShare(cks: cks, secret: secret, amount: BigInt.from(amount))],
          addr: addr.addr,
          asset: qrSheAsset,
          fee: BigInt.zero,
          r: blind,
          ct: ct,
          book: QrNetwork.regtest(genesisTimeMs: BigInt.from(1797574232000)).book,
        );
        _add(ledger, <Object?>[
          {'kind': qrKindClaim, 'core': anchored.core, 'cts': <Uint8List>[anchored.ct]},
        ], <Map<String, Object>>[], <Uint8List>[anchored.cm]);
      } else {
        _add(ledger, <Object?>[], <Map<String, Object>>[], <Uint8List>[]);
      }
      if (height < 8) {
        expect(ledger.claimable, BigInt.zero, reason: 'nothing is credited at $height');
      } else if (height < 17) {
        expect(ledger.claimable, BigInt.from(amount), reason: 'the credit of block 8 is Claimable at $height, with no anchor to wait for');
      } else {
        expect(ledger.claimable, BigInt.zero, reason: 'the claim block collected the share at $height');
      }
      if (height < 32) {
        expect(ledger.spendable, BigInt.zero, reason: 'the claim note is not anchored at $height');
      }
    }
    expect(ledger.spendable, open.value);
    final again = QrWalletLedger(keys: keys, codes: QrPrivateCodes.fresh(birth: 1));
    again.restore(QrLedgerSnapshot.fromJson(ledger.snapshot().toJson(), keys));
    expect(again.spendable, ledger.spendable);
    expect(again.claimable, BigInt.zero);
  }, timeout: const Timeout(Duration(minutes: 2)));
}
