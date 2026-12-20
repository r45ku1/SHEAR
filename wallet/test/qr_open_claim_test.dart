// An open claim names the note and carries no proof. Spendable is untouched
// because the builder never sees a ledger.
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/qr/qr_block.dart';
import 'package:shear_wallet/qr/qr_claim_tx.dart';
import 'package:shear_wallet/qr/qr_keys.dart';
import 'package:shear_wallet/qr/qr_suite.dart';

Uint8List _b(int n, int mark) => Uint8List(n)..[0] = mark;

void main() {
  test('an open claim names the note from the share and carries no proof', () {
    final cks = qrClaimKeySecret(_b(48, 4));
    final secret = _b(32, 9);
    const amount = 50;
    final anchor = _b(48, 1);
    final addr = _b(48, 3);
    final r = _b(32, 5);
    final ct = _b(qrDeliveryCtBytes, 6);
    final book = _b(48, 8);
    final built = qrBuildOpenClaim(
      anchor: anchor,
      shares: [QrClaimShare(cks: cks, secret: secret, amount: BigInt.from(amount))],
      addr: addr,
      asset: qrSheAsset,
      fee: BigInt.one,
      r: r,
      ct: ct,
      book: book,
    );
    expect(built.proof, isNull, reason: 'the proof stays open until the prover seals it');
    expect(built.value, BigInt.from(amount - 1));
    expect(built.nfs, hasLength(qrClaimSlots));
    expect(built.core.length, qrClaimCoreLen);
    expect(String.fromCharCodes(built.core.sublist(0, 4)), 'QCL1');

    final first = qrClaimNullifier(cks, secret);
    expect(built.nfs.first, first);
    final nfs = <Uint8List>[first];
    for (var j = 1; j < qrClaimSlots; j++) {
      Uint8List part(int k) => qrH('dummy', [cks, first, Uint8List.fromList([2 * j + k])]);
      nfs.add(qrClaimNullifier(part(0), Uint8List.sublistView(part(1), 0, 32)));
    }
    for (var i = 0; i < qrClaimSlots; i++) {
      expect(built.nfs[i], nfs[i], reason: 'slot $i');
    }
    final rho = qrClaimOutputRho(nfs);
    final cm = qrNoteCommit(value: BigInt.from(amount - 1), asset: qrSheAsset, addr: addr, rho: rho, r: r);
    expect(built.cm, cm);
    expect(built.digest, qrH('claimTx', [built.core, qrH('ct', [ct]), book]));
  });
}
