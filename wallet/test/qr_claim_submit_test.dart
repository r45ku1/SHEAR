// A claim is sent only after the prover seals it, and only for a share the
// anchor holds. Sealing does not pay the wallet: Spendable stays what the
// chain has already anchored.
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/qr/qr_block.dart';
import 'package:shear_wallet/qr/qr_claim_tx.dart';
import 'package:shear_wallet/qr/qr_keys.dart';
import 'package:shear_wallet/qr/qr_private_codes.dart';
import 'package:shear_wallet/qr/qr_suite.dart';
import 'package:shear_wallet/qr/qr_tree.dart';
import 'package:shear_wallet/qr/qr_wallet_ledger.dart';

Uint8List _b(int n, int mark) => Uint8List(n)..[0] = mark;

void main() {
  final cks = qrClaimKeySecret(_b(48, 4));
  final secret = _b(32, 9);
  final addr = _b(48, 3);
  final r = _b(32, 5);
  final ct = _b(qrDeliveryCtBytes, 6);
  final book = _b(48, 8);

  QrOpenClaim seal({required int anchorSize, required List<Uint8List> leaves, int index = 0, Uint8List Function(List<QrClaimSlot> slots, Uint8List digest)? prove}) {
    return qrSealClaim(
      anchorSize: anchorSize,
      claimLeaves: leaves,
      shares: [QrClaimShare(cks: cks, secret: secret, amount: BigInt.from(50), index: index)],
      addr: addr,
      asset: qrSheAsset,
      fee: BigInt.one,
      r: r,
      ct: ct,
      book: book,
      prove: prove ?? (List<QrClaimSlot> slots, Uint8List digest) => Uint8List.fromList([9]),
    );
  }

  test('a share the anchor does not hold is not sealed', () {
    expect(
      () => seal(anchorSize: 0, leaves: const <Uint8List>[]),
      throwsA(isA<QrError>().having((e) => e.reason, 'reason', 'qr_build_unanchored')),
    );
    final leaf = _b(48, 2);
    expect(
      () => seal(anchorSize: 1, leaves: [leaf], index: 1),
      throwsA(isA<QrError>().having((e) => e.reason, 'reason', 'qr_build_unanchored')),
    );
  });

  test('an empty proof is not a claim', () {
    final leaf = _b(48, 2);
    expect(
      () => seal(anchorSize: 1, leaves: [leaf], prove: (List<QrClaimSlot> slots, Uint8List digest) => Uint8List(0)),
      throwsA(isA<QrError>().having((e) => e.reason, 'reason', 'qr_claim_unproven')),
    );
  });

  test('an open claim is not sent', () {
    final open = qrBuildOpenClaim(
      anchor: _b(48, 1),
      shares: [QrClaimShare(cks: cks, secret: secret, amount: BigInt.from(50))],
      addr: addr,
      asset: qrSheAsset,
      fee: BigInt.one,
      r: r,
      ct: ct,
      book: book,
    );
    expect(open.proof, isNull);
    expect(
      () => qrClaimPeerItem(open),
      throwsA(isA<QrError>().having((e) => e.reason, 'reason', 'qr_claim_unproven')),
    );
  });

  test('the prover seals the anchored share and the wallet is not paid', () {
    final leaf = _b(48, 2);
    final later = _b(48, 3);
    final tree = QrNoteTree()..append(leaf, mark: true);
    final pathAtAnchor = tree.path(0);
    final rootAtAnchor = tree.root();
    tree.append(later);
    final open = qrBuildOpenClaim(
      anchor: rootAtAnchor,
      shares: [QrClaimShare(cks: cks, secret: secret, amount: BigInt.from(50), index: 0)],
      addr: addr,
      asset: qrSheAsset,
      fee: BigInt.one,
      r: r,
      ct: ct,
      book: book,
    );
    final keys = QrWalletKeys.fromSeed(Uint8List(32)..[0] = 7);
    final ledger = QrWalletLedger(keys: keys, codes: QrPrivateCodes.fresh(birth: 0));
    final sealed = seal(
      anchorSize: 1,
      leaves: [leaf, later],
      prove: (slots, digest) {
        expect(slots, hasLength(qrClaimSlots));
        expect(slots.first.dummy, isFalse);
        expect(slots.first.index, 0);
        expect(slots.first.secret, secret);
        expect(slots.first.siblings, pathAtAnchor);
        expect(slots.first.siblings, isNot(tree.path(0)));
        expect(slots[1].dummy, isTrue);
        expect(digest, open.digest);
        return Uint8List.fromList([9]);
      },
    );
    expect(sealed.proof, Uint8List.fromList([9]));
    expect(sealed.core, open.core);
    expect(sealed.value, open.value);
    expect(sealed.digest, open.digest);
    final item = qrClaimPeerItem(sealed);
    expect(item.kind, qrKindClaim);
    expect(item.core, sealed.core);
    expect(item.cts, [ct]);
    expect(item.proof, sealed.proof);
    expect(ledger.spendable, BigInt.zero);
    expect(ledger.claimable, BigInt.zero);
    expect(ledger.notes, isEmpty);
  });
}
