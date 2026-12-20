// The wallet core on the new chain: a wallet's scan of a block from its scan-only body (R158), as
// crypto/qr/scan.js. A node serves a block's cores and delivery ciphertexts with the proofs
// dropped and their root kept (QNode.serveScan), with the block's coinbase and template. The
// wallet holds the chain's headers (checked for links and work) and its own copy of the note
// tree and the claim tree; it reads a block only once the body is the one its header names, counts
// a note only once the note it opened is the one whose commitment the block put in the tree, and
// takes a credit only once the credits make the claim root the block names.
//
// What binds a scan-only body to the block: the header's body root covers the template and the
// coinbase digest; the template's core, delivery and proof roots cover the items in order (the
// proof root stands for the dropped proofs); and the template's note root is the note tree after
// the block, so every money note's commitment has the place the wallet gives it.
// Checked against the chain by test/qr_scan_vector_test.dart (crypto/vectors/qr_scan.json).
import 'dart:typed_data';

import 'qr_block.dart';
import 'qr_keys.dart';
import 'qr_suite.dart';
import 'qr_tree.dart';

/// A money note a block put in the note tree: the block item it came from (`at`), its
/// commitment, the ciphertext that delivers it, and its position in the tree.
class QrScanNote {
  QrScanNote(this.at, this.cm, this.ct, this.position);
  final int at;
  final Uint8List cm;
  final Uint8List ct;
  final int position;
}

/// A DINS credit a block put in the claim tree: the share commitment, its amount, and its position.
class QrScanCredit {
  QrScanCredit(this.commitment, this.amount, this.position);
  final Uint8List commitment;
  final BigInt amount;
  final int position;
}

/// What a scan of one block gives: ok with its notes and credits, or the reason it was refused
/// (both trees unchanged):
///   scan_shape      not a scan-only body: proofs present, ciphertexts dropped, or parts missing
///                   or malformed (`scan_shape:reason` with the chain's reason when a part cannot be read)
///   scan_header     the template and coinbase are not the ones the header names
///   scan_body       the items are not the ones the template names
///   scan_note_root  the block's notes do not make the note root the block names after it: the
///                   wallet's tree is not the chain's before this block (a block left out)
///   scan_claim_root the credits served do not make the claim root the block names after it
///   scan_lock_root  the block's lock leaves do not make the lock root the block names after it
class QrScanResult {
  QrScanResult._(this.reason, this.notes, this.credits, this.claimNullifiers);
  factory QrScanResult.refused(String reason) => QrScanResult._(reason, const [], const [], const []);
  final String? reason;
  final List<QrScanNote> notes;
  final List<QrScanCredit> credits;
  final List<Uint8List> claimNullifiers;
  bool get ok => reason == null;
}

/// Read one block from its scan-only body. header: the block's 128-byte header, from the wallet's
/// checked chain. served: { coinbase, template, body, credits } as qrWireDecode gives serveScan's
/// answer. tree and claimTree: the wallet's note tree and claim tree up to the block before; the
/// block's notes and credits are appended only when all of the block holds. Never throws: a refusal
/// is a reason, both trees as they were.
///
/// pick: asked once the whole block holds, before its notes go in the tree, with the block's notes
/// in tree order; the places it names (in that list) are marked in the tree, so the wallet keeps
/// their paths to spend them. What it throws refuses the block as the chain's reasons do.
///
/// lockRoot: asked with the block's items once the rest holds; the lock root the wallet's own
/// lock tree would have after them (qr_lock_book.dart). It must be the one the block names.
QrScanResult qrScanBlock(Uint8List header, Object? served, QrNoteTree tree, QrNoteTree claimTree,
    {Set<int> Function(List<QrTxNote> notes)? pick, Uint8List Function(List<Object?> items)? lockRoot}) {
  final List<({int at, QrTxNote note})> notes;
  final List<({Uint8List commitment, BigInt amount})> credits;
  final List<Uint8List> leaves;
  final List<Uint8List> claimNullifiers;
  Set<int> marked = const {};
  try {
    final s = served is Map ? served : const <String, Object?>{};
    final coinbase = s['coinbase'];
    final template = s['template'];
    final body = s['body'];
    final rawCredits = s['credits'];
    if (rawCredits is! List || rawCredits.any((c) => !_creditShape(c))) return QrScanResult.refused('scan_shape');
    if (body is! Map || body['items'] is! List || body['proofRoot'] is! Uint8List || body.containsKey('deliveryRoot')) {
      return QrScanResult.refused('scan_shape');
    }
    // Wire values the chain reads as objects: a record, a list, bytes.
    if (template is! Map && template is! List && template is! Uint8List) return QrScanResult.refused('scan_shape');
    if (template is Map && template.containsKey('coinbase')) return QrScanResult.refused('scan_shape');
    final digest = qrCoinbaseDigest(coinbase);
    if (template is! Map) throw QrError('qr_body_parts');
    if (!qrSameBytes(qrBodyRootFrom(template, digest), qrDecodeHeader(header).bodyRoot)) return QrScanResult.refused('scan_header');
    final items = body['items'] as List<Object?>;
    final roots = qrTierRoots(items, null, body['proofRoot']);
    if (!qrSameBytes(roots.core, template['coreRoot']) ||
        !qrSameBytes(roots.delivery, template['deliveryRoot']) ||
        !qrSameBytes(roots.proof, template['proofRoot']) ||
        BigInt.from(items.length) != template['items']) {
      return QrScanResult.refused('scan_body');
    }
    final txs = qrPrunedTxNotes(items);
    notes = [
      for (var at = 0; at < txs.length; at++)
        for (final n in txs[at]) (at: at, note: n),
    ];
    if (!qrSameBytes(tree.rootWith([for (final n in notes) n.note.cm]), template['noteRoot'])) {
      return QrScanResult.refused('scan_note_root');
    }
    credits = [for (final c in rawCredits) (commitment: (c as Map)['commitment'] as Uint8List, amount: _creditAmount(c['amount']))];
    leaves = [for (final c in credits) qrClaimLeaf(c.commitment, c.amount)];
    final wantClaim = template['claimRoot'];
    if (wantClaim is! Uint8List) throw QrError('qr_body_parts');
    if (!qrSameBytes(claimTree.rootWith(leaves), wantClaim)) return QrScanResult.refused('scan_claim_root');
    claimNullifiers = qrPrunedClaimNullifiers(items);
    if (lockRoot != null) {
      final wantLock = template['lockRoot'];
      if (wantLock is! Uint8List) throw QrError('qr_body_parts');
      if (!qrSameBytes(lockRoot(items), wantLock)) return QrScanResult.refused('scan_lock_root');
    }
    if (pick != null) marked = pick([for (final n in notes) n.note]);
  } on QrError catch (e) {
    return QrScanResult.refused('scan_shape:${e.reason}');
  } catch (e) {
    return QrScanResult.refused('scan_shape:${e.runtimeType}');
  }
  return QrScanResult._(
    null,
    [
      for (final (k, n) in notes.indexed) QrScanNote(n.at, n.note.cm, n.note.ct, tree.append(n.note.cm, mark: marked.contains(k))),
    ],
    [
      for (var i = 0; i < credits.length; i++) QrScanCredit(credits[i].commitment, credits[i].amount, claimTree.append(leaves[i])),
    ],
    claimNullifiers,
  );
}

bool _creditShape(Object? c) {
  if (c is! Map) return false;
  final keys = [for (final k in c.keys) '$k']..sort();
  return keys.length == 2 && keys[0] == 'amount' && keys[1] == 'commitment';
}

BigInt _creditAmount(Object? v) {
  if (v is int) {
    if (v < 0) throw QrError('qr_credit_amount');
    return BigInt.from(v);
  }
  if (v is BigInt) {
    if (v.isNegative || v.bitLength > 64) throw QrError('qr_credit_amount');
    return v;
  }
  throw QrError('qr_credit_amount');
}

/// Does a note the wallet opened from a ciphertext count? Only when it is the note whose
/// commitment the block put at that place (scan.js noteCounts): value, asset, addr (the wallet's
/// own owner tag for the diversifier the ciphertext names), rho (from the transaction's
/// nullifiers and the output's index) and r as the wallet holds them. A ciphertext that says
/// another value, asset, owner or blinding gives a note that is not counted.
bool qrNoteCounts(Uint8List? foundCm, {required BigInt value, required Uint8List asset, required Uint8List addr, required Uint8List rho, required Uint8List r}) {
  try {
    return qrSameBytes(qrNoteCommit(value: value, asset: asset, addr: addr, rho: rho, r: r), foundCm);
  } on QrError {
    return false;
  }
}
