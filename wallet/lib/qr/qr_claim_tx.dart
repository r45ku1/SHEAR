// An open claim: the transaction core a wallet can name before the prover runs.
// The proof stays empty. Nothing here adds a note or changes Spendable.
import 'dart:typed_data';

import 'qr_block.dart';
import 'qr_keys.dart';
import 'qr_suite.dart';
import 'qr_tree.dart';

/// One real share in a claim. The secret is used to name the nullifier and is
/// not kept by [qrBuildOpenClaim].
class QrClaimShare {
  QrClaimShare({required this.cks, required this.secret, required this.amount, this.index = 0});

  final Uint8List cks;
  final Uint8List secret;
  final BigInt amount;

  /// This share's leaf in the claim tree.
  final int index;
}

/// One slot the prover sees. A dummy fills an unused slot. The secret is not
/// kept after [qrSealClaim] returns.
class QrClaimSlot {
  QrClaimSlot({required this.cks, required this.secret, required this.amount, required this.index, required this.siblings, required this.dummy});

  final Uint8List cks;
  final Uint8List secret;
  final BigInt amount;
  final int index;
  final List<Uint8List> siblings;
  final bool dummy;
}

/// What the wallet asks its prover for: the slots, then the claim digest.
typedef QrClaimProver = Uint8List Function(List<QrClaimSlot> slots, Uint8List digest);

/// The public claim, with the proof still open.
class QrOpenClaim {
  QrOpenClaim({required this.core, required this.cm, required this.nfs, required this.value, required this.digest, required this.proof, required this.ct});

  final Uint8List core;
  final Uint8List cm;
  final List<Uint8List> nfs;
  final BigInt value;

  /// What the prover binds. Null until the core is built.
  final Uint8List? digest;

  /// The proof bytes. Null while the claim is open.
  final Uint8List? proof;

  /// The note ciphertext that rides with the claim. Not a secret.
  final Uint8List ct;
}

/// The peer item a node takes for a claim: kind, core, ciphertext, proof.
class QrClaimWire {
  QrClaimWire({required this.kind, required this.core, required this.cts, required this.proof});

  final int kind;
  final Uint8List core;
  final List<Uint8List> cts;
  final Uint8List proof;
}

/// The claim core for [shares] (1 to [qrClaimSlots]). Dummy slots fill the rest. The proof
/// is left open: this does not prove, submit, or pay the wallet.
QrOpenClaim qrBuildOpenClaim({
  required Uint8List anchor,
  required List<QrClaimShare> shares,
  required Uint8List addr,
  required Uint8List asset,
  required BigInt fee,
  required Uint8List r,
  required Uint8List ct,
  required Uint8List book,
}) {
  if (shares.isEmpty || shares.length > qrClaimSlots) throw QrError('qr_build_claim');
  if (ct.length != qrDeliveryCtBytes) throw QrError('qr_tx_ct_len');
  if (fee.isNegative) throw QrError('qr_build_claim_funds');
  final first = qrClaimNullifier(shares.first.cks, shares.first.secret);
  final nfs = <Uint8List>[];
  var total = BigInt.zero;
  for (final share in shares) {
    if (share.amount.isNegative) throw QrError('qr_build_claim_funds');
    nfs.add(qrClaimNullifier(share.cks, share.secret));
    total += share.amount;
  }
  if (fee > total) throw QrError('qr_build_claim_funds');
  for (var j = shares.length; j < qrClaimSlots; j++) {
    Uint8List part(int k) => qrH('dummy', [shares.first.cks, first, Uint8List.fromList([2 * j + k])]);
    nfs.add(qrClaimNullifier(part(0), Uint8List.sublistView(part(1), 0, 32)));
  }
  final value = total - fee;
  final cm = qrNoteCommit(value: value, asset: asset, addr: addr, rho: qrClaimOutputRho(nfs), r: r);
  final core = Uint8List(qrClaimCoreLen);
  core.setRange(0, 4, 'QCL1'.codeUnits);
  var at = 4;
  void put48(Uint8List b) {
    core.setRange(at, at + qrDigestLen, qrNeed48(b, 'claim'));
    at += qrDigestLen;
  }

  put48(anchor);
  for (final n in nfs) {
    put48(n);
  }
  put48(cm);
  core.setRange(at, at + 8, qrU64le(fee, 'fee'));
  final digest = qrH('claimTx', [core, qrH('ct', [ct]), qrNeed48(book, 'book')]);
  return QrOpenClaim(core: core, cm: cm, nfs: nfs, value: value, digest: digest, proof: null, ct: ct);
}

List<Uint8List> _zeroSiblings() => List<Uint8List>.generate(qrTreeDepth, (_) => Uint8List(qrDigestLen));

/// Seal [shares] that sit inside the claim-tree anchor of the first
/// [anchorSize] leaves. [prove] is the wallet's prover. It is handed each
/// slot, including that anchor's path, and the digest, and it returns the
/// proof. An empty proof is refused. The slots are not kept, and Spendable
/// does not move.
QrOpenClaim qrSealClaim({
  required int anchorSize,
  required List<Uint8List> claimLeaves,
  required List<QrClaimShare> shares,
  required Uint8List addr,
  required Uint8List asset,
  required BigInt fee,
  required Uint8List r,
  required Uint8List ct,
  required Uint8List book,
  required QrClaimProver prove,
}) {
  if (shares.isEmpty || shares.length > qrClaimSlots) throw QrError('qr_build_claim');
  if (anchorSize < 0 || shares.any((share) => share.index < 0 || share.index >= anchorSize)) {
    throw QrError('qr_build_unanchored');
  }
  if (claimLeaves.length < anchorSize) throw QrError('qr_tree_size');
  final anchor = qrTreeRootAt(claimLeaves, anchorSize);
  final open = qrBuildOpenClaim(anchor: anchor, shares: shares, addr: addr, asset: asset, fee: fee, r: r, ct: ct, book: book);
  final slots = <QrClaimSlot>[
    for (final share in shares)
      QrClaimSlot(
        cks: share.cks,
        secret: share.secret,
        amount: share.amount,
        index: share.index,
        siblings: qrTreePathAt(claimLeaves, share.index, anchorSize),
        dummy: false,
      ),
  ];
  final first = open.nfs.first;
  for (var j = shares.length; j < qrClaimSlots; j++) {
    Uint8List part(int k) => qrH('dummy', [shares.first.cks, first, Uint8List.fromList([2 * j + k])]);
    slots.add(QrClaimSlot(
      cks: part(0),
      secret: Uint8List.sublistView(part(1), 0, 32),
      amount: BigInt.zero,
      index: 0,
      siblings: _zeroSiblings(),
      dummy: true,
    ));
  }
  final digest = open.digest;
  if (digest == null) throw QrError('qr_claim_unproven');
  final proof = prove(slots, digest);
  if (proof.isEmpty) throw QrError('qr_claim_unproven');
  return QrOpenClaim(core: open.core, cm: open.cm, nfs: open.nfs, value: open.value, digest: digest, proof: proof, ct: open.ct);
}

/// The peer item for a sealed [claim]. An open claim, or an empty proof, is refused.
QrClaimWire qrClaimPeerItem(QrOpenClaim claim) {
  final proof = claim.proof;
  if (proof == null || proof.isEmpty) throw QrError('qr_claim_unproven');
  return QrClaimWire(kind: qrKindClaim, core: claim.core, cts: [claim.ct], proof: proof);
}
