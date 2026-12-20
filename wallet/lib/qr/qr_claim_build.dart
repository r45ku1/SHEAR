// A claim of mined credit, as the wallet builds it (order C-1141; whitepaper section 5;
// crypto/qr/dins.js and tx_build.js honestQClaim are the rule this follows byte for byte). A
// claim opens up to 26 of the wallet's credited shares under an anchor of the claim tree, shows
// one nullifier for each of its 26 slots (unused slots are dummies made from the first share),
// and mints one hidden note of their summed credit less the levy, sealed to the wallet's own
// main code. The result holds the public transaction and the prover's input file; the input
// file names the claim key secret and the share secrets, so it is handed to the prover and
// kept nowhere.
import 'dart:math';
import 'dart:typed_data';

import 'qr_block.dart';
import 'qr_claim_rule.dart';
import 'qr_claim_tx.dart';
import 'qr_keys.dart';
import 'qr_note_seal.dart';
import 'qr_suite.dart';
import 'qr_tree.dart';
import 'qr_wallet_ledger.dart';
import 'qr_wire.dart';

/// The random values of one build: the note's blind and its ciphertext's seal values. A wallet
/// draws them from the system's secure source; a test names them.
class QrClaimRandom {
  QrClaimRandom({required this.blind, this.seal});
  final Uint8List blind;
  final QrSealRandom? seal;
}

class QrBuiltClaim {
  QrBuiltClaim._({
    required this.anchor,
    required this.nfs,
    required this.cm,
    required this.fee,
    required this.value,
    required this.core,
    required this.ct,
    required this.digest,
    required this.circuit,
    required this.claimed,
  });

  final Uint8List anchor;
  final List<Uint8List> nfs;
  final Uint8List cm;
  final BigInt fee;

  /// The note the claim mints: the credit of its shares less the levy.
  final BigInt value;
  final Uint8List core;
  final Uint8List ct;

  /// What the proof is bound to: the core, the ciphertext and the book.
  final Uint8List digest;

  /// The prover's input file (crypto/qr/spend_export.js claimCircuitInputs). It names secrets.
  final Map<String, Object?> circuit;

  /// The wallet's shares this claim collects.
  final List<QrClaimableShare> claimed;

  /// The wire item a node takes, with the proof: as a value, and as its bytes.
  Map<String, Object?> wireItem(Uint8List proof) => <String, Object?>{'kind': qrKindClaim, 'core': core, 'cts': [ct], 'proof': proof};
  Uint8List item(Uint8List proof) => qrWireEncode(wireItem(proof));
}

List<int> _list(Uint8List b) => List<int>.of(b);

/// Build a claim with levy `fee` for the network `book`. `positions` names the shares to claim
/// by their place in the claim tree (1 to 26); without it the wallet takes its oldest claimable
/// shares, up to 26, leaving out `exclude` (shares of claims already on their way). Refused with
/// a QrError before anything is built: qr_claim_fee, qr_claim_no_anchor, qr_claim_none (no
/// share to claim), qr_claim_share (not a claimable share of this wallet), qr_claim_secret (the
/// wallet does not hold the share's secret), qr_claim_funds (the levy takes it all).
QrBuiltClaim qrBuildClaim({
  required QrWalletLedger ledger,
  required BigInt fee,
  required Uint8List book,
  List<int>? positions,
  Set<int> exclude = const {},
  QrClaimRandom? random,
}) {
  final u64 = (BigInt.one << 64) - BigInt.one;
  if (fee <= BigInt.zero || fee > u64) throw QrError('qr_claim_fee');
  qrNeed48(book, 'book');
  final held = ledger.claimableShares;
  final List<QrClaimableShare> picked;
  if (positions != null && positions.isNotEmpty) {
    if (positions.length > qrClaimSlots || positions.toSet().length != positions.length) throw QrError('qr_claim_share');
    picked = [];
    for (final p in positions) {
      final hit = held.where((s) => s.position == p);
      if (hit.isEmpty) throw QrError('qr_claim_share');
      picked.add(hit.first);
    }
  } else {
    picked = held.where((s) => !exclude.contains(s.position)).take(qrClaimSlots).toList();
    if (picked.isEmpty) throw QrError('qr_claim_none');
  }

  final keys = ledger.keys;
  final cks = qrClaimKeySecret(keys.sk);
  final shares = <QrClaimShare>[];
  var total = BigInt.zero;
  for (final s in picked) {
    final secret = ledger.shareSecret(s.commitment);
    if (secret == null) throw QrError('qr_claim_secret');
    shares.add(QrClaimShare(cks: cks, secret: secret, amount: s.amount, index: s.position));
    total += s.amount;
  }
  if (total <= fee) throw QrError('qr_claim_funds');
  final value = total - fee;

  final own = keys.address(0);
  final ownKeys = qrDeliveryKeys(keys.seed, 0);
  final rng = Random.secure();
  final r = qrNeed32(random?.blind ?? Uint8List.fromList(List<int>.generate(32, (_) => rng.nextInt(256))), 'r');
  final ct = qrSealNote(xPublic: ownKeys.xPublic, hqcPublic: ownKeys.hqcPublic, value: value, asset: qrSheAsset, d: own.d, r: r, rand: random?.seal);
  // Every claimable share is in the claim tree as the last block read left it (the ledger counts
  // no other), and that tree's root is the claim's anchor: one the next block takes.
  final under = ledger.claimAnchorPaths([for (final s in picked) s.position]);
  if (under == null) throw QrError('qr_claim_no_anchor');
  final anchor = under.root;
  final open = qrBuildOpenClaim(anchor: anchor, shares: shares, addr: own.addr, asset: qrSheAsset, fee: fee, r: r, ct: ct, book: book);
  final digest = open.digest;
  if (digest == null) throw QrError('qr_claim_unproven');

  final slots = <Map<String, Object?>>[
    for (final s in shares)
      <String, Object?>{
        'cks': _list(s.cks),
        's': _list(s.secret),
        'amount': s.amount.toString(),
        'index_bits': [for (var l = 0; l < qrTreeDepth; l++) ((s.index >> l) & 1) == 1],
        'siblings': [for (final sib in under.paths[s.index]!) _list(sib)],
        'dummy': false,
      },
  ];
  final first = open.nfs.first;
  for (var j = shares.length; j < qrClaimSlots; j++) {
    Uint8List part(int k) => qrH('dummy', [cks, first, Uint8List.fromList([2 * j + k])]);
    slots.add(<String, Object?>{
      'cks': _list(part(0)),
      's': _list(part(1).sublist(0, 32)),
      'amount': '0',
      'index_bits': List<bool>.filled(qrTreeDepth, false),
      'siblings': [for (var l = 0; l < qrTreeDepth; l++) List<int>.filled(qrDigestLen, 0)],
      'dummy': true,
    });
  }
  final circuit = <String, Object?>{
    'shape': 'claim',
    'anchor': _list(anchor),
    'nfs': [for (final n in open.nfs) _list(n)],
    'cm': _list(open.cm),
    'rho': _list(qrClaimOutputRho(open.nfs)),
    'fee': fee.toString(),
    'digest': _list(digest),
    'slots': slots,
    'output': <String, Object?>{'addr': _list(own.addr), 'value': value.toString(), 'asset': _list(qrSheAsset), 'r': _list(r)},
  };
  return QrBuiltClaim._(anchor: anchor, nfs: open.nfs, cm: open.cm, fee: fee, value: value, core: open.core, ct: ct, digest: digest, circuit: circuit, claimed: picked);
}
