// A wallet's own notes on the new chain, and its Spendable (C-519: every figure from the chain; the
// Owner's rule: Spendable is what a send can actually use, never painted). Blocks are read in
// order from block 1, each only once the whole of it holds against its header (qr_scan.dart). For
// each money note a block puts in the tree, the wallet tries the delivery keys its private codes
// name for that block (qr_private_codes.dart); a note it opens counts only when it is the very
// note whose commitment the block put there, with the rho the transaction gives it. It is marked
// in the tree, so its path stays known for a spend. A note is spent once a block shows its
// nullifier.
//
// Spendable after block H: the unspent SHE notes that the newest anchor a block at H + 1 may use
// holds (ledger.js anchor rule: a multiple of 8, 9 to 73 blocks back), so 9 to 16 blocks after a
// note is mined. Checked against the chain's reference wallet by test/qr_wallet_ledger_test.dart
// (crypto/vectors/qr_wallet_notes.json).
import 'dart:convert';
import 'dart:math' show max, min;
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show visibleForTesting;

import 'qr_block.dart';
import 'qr_claim_rule.dart';
import 'qr_keys.dart';
import 'qr_lock_book.dart';
import 'qr_mined_shares.dart';
import 'qr_note_seal.dart';
import 'qr_pay_code.dart';
import 'qr_private_codes.dart';
import 'qr_reserve.dart';
import 'qr_scan.dart';
import 'qr_state_text.dart';
import 'qr_suite.dart';
import 'qr_tree.dart';

/// The anchor rule (ledger.js): a spend in block H anchors to the tree after block h, h a
/// multiple of 8 and H - h from 9 to 73.
const int qrAnchorStep = 8;
const int qrAnchorMinDepth = 9;
const int qrAnchorMaxDepth = 73;

/// Shares found to be the wallet's own: by commitment, the claim nullifier and the secret of each.
typedef QrCheckedShares = ({Map<String, String> nullifiers, Map<String, String> secrets});

/// How many shares were checked on this thread.
@visibleForTesting
int debugSharesChecked = 0;

/// Every share of the miner's file `text`, checked with the wallet's claim key: all of them, or a refusal.
QrCheckedShares qrCheckMinedShares(Uint8List cks, String text) {
  final tag = qrClaimKeyTag(cks);
  final nullifiers = <String, String>{}, secrets = <String, String>{};
  for (final share in qrMinedSharesFromText(text)) {
    debugSharesChecked++;
    if (!qrSameBytes(qrShareCommit(tag, share.secret), share.commitment)) throw QrError('mined_share');
    final commitment = _hex(share.commitment);
    nullifiers[commitment] = _hex(qrClaimNullifier(cks, share.secret));
    secrets[commitment] = _hex(share.secret);
  }
  return (nullifiers: nullifiers, secrets: secrets);
}

/// The newest anchor height a block at `height` may use, or null when there is none yet.
int? qrNewestAnchor(int height) {
  if (height < 1) throw QrError('qr_height');
  if (height < qrAnchorMinDepth) return null;
  return (height - qrAnchorMinDepth) ~/ qrAnchorStep * qrAnchorStep;
}

/// The last block that can name the anchor after block `anchor`: one block on, it is too deep. The
/// node's own rule (crypto/qr/ledger.js anchorHeights, and freshHeights for a claim): H - anchor is at
/// most [qrAnchorMaxDepth]. The node knows an anchor by its root, so a transaction can be mined for
/// longer while later anchors have the same one: [QrWalletLedger.lastMinable].
int qrLastMinable(int anchor) => anchor + qrAnchorMaxDepth;

/// The most blocks past the height a send, a lock, a merge or a Reserve action was built at in which
/// its own anchor can be named: its newest anchor lies at least [qrAnchorMinDepth] below the block
/// after that height. The fewest is 7 less (an anchor comes every 8 blocks).
const int qrMinableMost = 1 - qrAnchorMinDepth + qrAnchorMaxDepth;

/// What a transaction the wallet built was built under: what [QrWalletLedger.lastMinable] works out
/// its last block from. A tree only grows, so on one chain two anchors have the same root when they
/// have the same size.
class QrAnchorHold {
  const QrAnchorHold({required this.at, this.anchor, this.size, this.lockSize, this.claim = false, this.root, this.voteIn, this.withdrawIn});

  /// The wallet's height when it was built.
  final int at;

  /// The height of its anchor, and the size of the tree there (the note tree's; the claim tree's for a
  /// claim of mined credit). Null when a wallet file does not say: the longest there is counts then.
  final int? anchor;
  final int? size;

  /// The size of the lock tree at that anchor, for a Reserve action: it names a root of both trees.
  final int? lockSize;

  /// Whether it is a claim of mined credit, whose anchor is the claim tree after any block.
  final bool claim;

  /// The root (hex) of the claim tree a claim names. A block above the first the claim was built on may be
  /// replaced: whether the chain still has that root is asked by it ([QrWalletLedger.claimRootStands]).
  /// Null for any other transaction, and for a claim from a wallet file of before it was kept.
  final String? root;

  /// The Reserve epoch whose ballot a vote counts in, and the epoch a withdrawal names: past its end a
  /// node refuses it (crypto/qr/ledger.js reserveMint, reserve_epoch), whatever its anchors.
  final int? voteIn;
  final int? withdrawIn;

  Map<String, Object?> toJson() => {
        'at': at,
        if (anchor != null) 'anchor': anchor,
        if (size != null) 'size': size,
        if (lockSize != null) 'lockSize': lockSize,
        if (claim) 'claim': 1,
        if (root != null) 'root': root,
        if (voteIn != null) 'voteIn': voteIn,
        if (withdrawIn != null) 'withdrawIn': withdrawIn,
      };

  /// Read back from [toJson]; what cannot be read is not known. Null when the height is not there.
  static QrAnchorHold? fromJson(Object? j) {
    if (j is! Map || j['at'] is! int) return null;
    int? known(String name) => switch (j[name]) { final int v when v >= 0 => v, _ => null };
    return QrAnchorHold(at: j['at'] as int, anchor: known('anchor'), size: known('size'), lockSize: known('lockSize'), claim: j['claim'] == 1,
        root: switch (j['root']) { final String v when RegExp(r'^[0-9a-f]{96}$').hasMatch(v) => v, _ => null },
        voteIn: known('voteIn'), withdrawIn: known('withdrawIn'));
  }
}

/// How many more blocks, from a tip at `tip`, until what block `height` made (a note or a lock)
/// is held by the anchor the next block may use: 0 once it is. The first anchor that holds it is
/// the tree after the next multiple of 8 at or after `height`; a block 9 deep may name it, so
/// the wallet can spend or vote with it from the tip 8 blocks after that anchor. That is 9 to 16
/// blocks after `height`, the 9 confirmations and the anchor cadence together.
int qrBlocksUntilHeld(int height, int tip) {
  final anchor = (height + qrAnchorStep - 1) ~/ qrAnchorStep * qrAnchorStep;
  final left = anchor + qrAnchorMinDepth - 1 - tip;
  return left < 0 ? 0 : left;
}

/// A note of this wallet.
class QrOwnNote {
  QrOwnNote({
    required this.height,
    required this.position,
    required this.cm,
    required this.value,
    required this.asset,
    required this.d,
    required this.r,
    required this.rho,
    required this.nf,
    required this.slot,
    required this.memo,
  });
  final int height;
  final int position;
  final Uint8List cm;
  final BigInt value;
  final Uint8List asset;
  final Uint8List d;
  final Uint8List r;
  final Uint8List rho;
  final Uint8List nf;

  /// The delivery key slot that opened it: 0 the main code, 1 to 8 a private code.
  final int slot;
  final Uint8List memo;

  /// The block that spent it, or null.
  int? spentAt;
}

/// One transaction of a block that made or spent a note of this wallet, as the block shows it:
/// its block and its place there, its kind (the chain's item kind, block.js KIND), the digest
/// that names it (block.js itemDigest; null when the wallet was not given its network's book),
/// for a Reserve action its mode (1 a withdrawal, 2 a claim of one period, 3 a vote; null for
/// any other item, and in a wallet file written before modes were kept),
/// the levy its core names, the block's time, and the places in the note tree of the wallet's
/// notes it made and spent. A Shearview History row is built from it and from the notes
/// (qr_history.dart); nothing in it is the wallet's own memory, so a read of the chain from its
/// start gives the same list.
class QrLanding {
  QrLanding({required this.height, required this.item, required this.kind, this.mode, required this.digest, required this.fee, required this.timeMs, required this.made, required this.spent, this.pays});
  final int height;
  final int item;
  final int kind;
  final int? mode;
  final Uint8List? digest;
  final BigInt? fee;
  final BigInt timeMs;
  final List<int> made;
  final List<int> spent;

  /// Of a send that spends a note of this wallet: the commitment of its first note, the one it pays. Null for
  /// any other item, and in a wallet file written before this was kept.
  final Uint8List? pays;

  Map<String, Object?> toJson() => {
        'h': height,
        'item': item,
        'kind': kind,
        if (mode != null) 'mode': mode,
        'digest': digest == null ? null : qrHexOf(digest!),
        'fee': fee?.toString(),
        'timeMs': timeMs.toString(),
        'made': made,
        'spent': spent,
        if (pays != null) 'pays': qrHexOf(pays!),
      };
}

/// A saved state of a ledger, to go back to when the chain goes over to another branch.
///
/// It has two forms. The whole form carries everything, and any ledger of the same keys can be
/// set to it: the wallet file's own state, and the state a wallet goes back to when a branch it
/// was reading does not hold. The light form ([QrWalletLedger.snapshot] with `light`) is what
/// the wallet keeps every few blocks to go back to an earlier block of its own chain. The lists
/// that only grow with the chain (every mining credit, every claim nullifier seen) are not copied
/// into it: an earlier state has the first part of each, so it keeps the two lengths, and a
/// ledger goes back by cutting its own lists there. The shares a wallet was given are not in it
/// either: going back never takes a share away. Kept whole, each of these states held its own
/// copy of every credit on the chain, and a wallet file grew with the square of the chain.
/// Nor are the wallet's notes, their paths and its locks: a light state says how many there were
/// ([noteCount]), and the ledger works them out of its own, unspent where the spend came later.
/// Light states used to hold them: about 64 copies of every note in each save. Such a state of an
/// older file is made one of these when the ledger gives back exactly what it holds
/// ([QrWalletLedger.lightenOwn]), and else stays as it is.
class QrLedgerSnapshot {
  QrLedgerSnapshot._(this.height, this._tree, this._claimTree, this._notes, this._spentAt, this._sizes, this._credits, this._creditHeights, this._claimSizes, this._shares,
      this._seenClaimNullifiers,
      {int? creditCount, int? claimNullifierCount, this.noteCount})
      : creditCount = creditCount ?? _credits!.length,
        claimNullifierCount = claimNullifierCount ?? _seenClaimNullifiers!.length;
  final int height;

  /// Whether this is the light form: the lengths of the chain-wide lists, not the lists.
  bool get light => _credits == null;

  /// How many notes the wallet had been given up to this state's block. Null for a state that holds
  /// its own notes: a whole one, and a light one of a file written before they were left out.
  final int? noteCount;
  bool get holdsNotes => noteCount == null;

  /// How many mining credits the chain had made up to this state's block, and how many claim
  /// nullifiers it had shown.
  final int creditCount;
  final int claimNullifierCount;

  /// The same state without its notes, paths and locks. Only for a ledger that gives them back.
  QrLedgerSnapshot _bare() => QrLedgerSnapshot._(height, _tree.bare(), _claimTree, const [], const [], _sizes, null, null, _claimSizes, const {}, null,
      creditCount: creditCount, claimNullifierCount: claimNullifierCount, noteCount: _notes.length)
    .._frontiers = _frontiers
    .._locks = _locks?.lighten();

  /// The same state without the lists of the chain; its own notes stay in it.
  QrLedgerSnapshot lighten() => light
      ? this
      : (QrLedgerSnapshot._(height, _tree, _claimTree, _notes, _spentAt, _sizes, null, null, _claimSizes, const {}, null, creditCount: creditCount, claimNullifierCount: claimNullifierCount)
        .._frontiers = _frontiers
        .._locks = _locks?.lightBallots());
  final QrTreeSnapshot _tree;
  final QrTreeSnapshot _claimTree;
  final List<QrOwnNote> _notes;
  final List<int?> _spentAt;
  final Map<int, int> _sizes;

  /// The note tree's frontier at each height an anchor may name: what a spend proves under.
  Map<int, QrTreeFrontier> _frontiers = {};

  /// The claim tree's root by its size, as the ledger had them ([QrWalletLedger.claimRootStands]). Null
  /// in the light form (an earlier block of the same chain: the ledger cuts its own) and from a wallet
  /// file, which does not hold them.
  Map<int, String>? _claimRoots;

  /// Every credit the chain made up to this state, and the block of each. Null in the light form.
  final List<QrScanCredit>? _credits;
  final List<int>? _creditHeights;
  final Map<int, int> _claimSizes;

  /// Commitment hex to the claim nullifier of a share this wallet opened. Empty in the light form.
  final Map<String, String> _shares;

  /// The notes this state holds at height 0: the genesis note, or none.
  List<QrOwnNote> get notesAtGenesis => [for (final n in _notes) if (n.height == 0) n];

  /// Commitment hex to the share's secret: what a claim of its credit is proved with.
  Map<String, String> _shareSecrets = {};

  /// The lock tree and this wallet's locks. Null only for a wallet that has read no block.
  QrLockBookSnapshot? _locks;

  /// The wallet's landings up to this state's block ([QrLanding]). Null in the light form (an
  /// earlier block of the same chain: the ledger cuts its own list there) and in a wallet file
  /// written before landings were kept.
  List<QrLanding>? _landings;

  /// Claim nullifiers the chain has shown, in the order it showed them. A share whose nullifier
  /// is here is collected. Null in the light form.
  final Set<String>? _seenClaimNullifiers;

  /// The wallet file's form. The light form writes `creditCount` and `claimNullifierCount` where
  /// the whole form writes `credits`, `shares` and `claimNullifiers`.
  Map<String, Object?> toJson() => {
        'height': height,
        'tree': _tree.toJson(),
        'claimTree': _claimTree.toJson(),
        if (light)
          'creditCount': creditCount
        else
          'credits': [
            for (var i = 0; i < _credits!.length; i++)
              {'commitment': qrHexOf(_credits[i].commitment), 'amount': _credits[i].amount.toString(), 'position': _credits[i].position, 'height': _creditHeights![i]},
          ],
        'claimSizes': {for (final e in _claimSizes.entries) '${e.key}': e.value},
        if (!light)
          'shares': [
            for (final e in _shares.entries) {'commitment': e.key, 'nullifier': e.value, 'secret': _shareSecrets[e.key]},
          ]..sort((a, b) => (a['commitment'] as String).compareTo(b['commitment'] as String)),
        // In the chain's order, not sorted: an earlier state is the first part of this list.
        if (light) 'claimNullifierCount': claimNullifierCount else 'claimNullifiers': _seenClaimNullifiers!.toList(),
        if (!holdsNotes) 'noteCount': noteCount else 'notes': [
          for (var i = 0; i < _notes.length; i++)
            {
              'height': _notes[i].height,
              'position': _notes[i].position,
              'cm': qrHexOf(_notes[i].cm),
              'value': _notes[i].value.toString(),
              'asset': qrHexOf(_notes[i].asset),
              'd': qrHexOf(_notes[i].d),
              'r': qrHexOf(_notes[i].r),
              'rho': qrHexOf(_notes[i].rho),
              'slot': _notes[i].slot,
              'memo': qrHexOf(_notes[i].memo),
              'spentAt': _spentAt[i],
            },
        ],
        'sizes': {for (final e in _sizes.entries) '${e.key}': e.value},
        'frontiers': {for (final e in _frontiers.entries) '${e.key}': e.value.toJson()},
        if (_locks != null) 'lockBook': _locks!.toJson(),
        if (_landings != null) 'landings': [for (final l in _landings!) l.toJson()],
      };

  /// [toJson] as pieces of text. `texts`: the ledger's own, so the credits of the chain are written once.
  Iterable<String> text([QrCreditTexts? texts]) {
    // A state to go back to never changes: its text is made once.
    return light && !holdsNotes ? _once() : _pieces(texts);
  }

  List<String>? _text;

  Iterable<String> _once() sync* {
    final kept = _text;
    if (kept != null) {
      yield* kept;
      return;
    }
    final made = <String>[];
    for (final piece in _pieces(null)) {
      made.add(piece);
      yield piece;
    }
    _text = made;
  }

  // The claim nullifiers in the chain's order, of a state taken only to be written ([QrWalletLedger.toWrite]).
  List<String>? _nullifiers;

  Iterable<String> _pieces(QrCreditTexts? texts) => qrTextObject([
        ('height', '$height'),
        ('tree', _tree.text()),
        ('claimTree', _claimTree.text()),
        if (light) ('creditCount', '$creditCount') else ('credits', (texts ?? QrCreditTexts()).of(_credits!, _creditHeights!)),
        ('claimSizes', jsonEncode({for (final e in _claimSizes.entries) '${e.key}': e.value})),
        if (!light) ('shares', qrTextList((_shares.keys.toList()..sort()).map((cm) => '{"commitment":"$cm","nullifier":"${_shares[cm]}","secret":${jsonEncode(_shareSecrets[cm])}}'))),
        if (light) ('claimNullifierCount', '$claimNullifierCount') else ('claimNullifiers', (texts ?? QrCreditTexts()).nullifiers(_nullifiers ?? _seenClaimNullifiers!.toList())),
        if (!holdsNotes) ('noteCount', '$noteCount') else ('notes', qrTextList(Iterable.generate(_notes.length, _noteText))),
        ('sizes', jsonEncode({for (final e in _sizes.entries) '${e.key}': e.value})),
        ('frontiers', qrTextObject(_frontiers.entries.map((e) => ('${e.key}', e.value.text)))),
        if (_locks != null) ('lockBook', _locks!.text()),
        if (_landings != null) ('landings', qrTextList(_landings!.map((l) => jsonEncode(l.toJson())))),
      ]);

  String _noteText(int i) {
    final n = _notes[i];
    return '{"height":${n.height},"position":${n.position},"cm":"${qrHexOf(n.cm)}","value":"${n.value}","asset":"${qrHexOf(n.asset)}","d":"${qrHexOf(n.d)}",'
        '"r":"${qrHexOf(n.r)}","rho":"${qrHexOf(n.rho)}","slot":${n.slot},"memo":"${qrHexOf(n.memo)}","spentAt":${_spentAt[i]}}';
  }

  /// Read back from [toJson] for the wallet of `keys`. Each note must be the one its own fields
  /// commit to, with this wallet's address and nullifier (qr_state_note), and each unspent note a
  /// path that leads to the tree's root (qr_state_tree); what is not the form is qr_state_shape.
  factory QrLedgerSnapshot.fromJson(Object? j, QrWalletKeys keys) {
    if (j is! Map) throw QrError('qr_state_shape');
    final height = j['height'];
    // A light state without its notes: how many there were, and no list of them.
    final bare = j.containsKey('noteCount');
    final noteCount = j['noteCount'];
    if (bare && (noteCount is! int || noteCount < 0 || j.containsKey('notes') || !j.containsKey('creditCount'))) throw QrError('qr_state_shape');
    final rawNotes = bare ? const <Object?>[] : j['notes'];
    final rawSizes = j['sizes'];
    if (height is! int || height < 0 || rawNotes is! List || rawSizes is! Map) throw QrError('qr_state_shape');
    final tree = QrTreeSnapshot.fromJson(j['tree']);
    final claimTree = j['claimTree'] == null ? QrNoteTree().snapshot() : QrTreeSnapshot.fromJson(j['claimTree']);
    final probe = QrNoteTree()..restore(tree);
    final notes = <QrOwnNote>[];
    final spentAt = <int?>[];
    // A note is in the file once: a second copy would count twice, and a spend seen on the
    // chain would mark only one of the two.
    final places = <int>{};
    final nullifiers = <String>{};
    for (final raw in rawNotes) {
      if (raw is! Map) throw QrError('qr_state_shape');
      final h = raw['height'], pos = raw['position'], slot = raw['slot'], spent = raw['spentAt'], v = raw['value'];
      if (h is! int || pos is! int || slot is! int || v is! String || (spent != null && spent is! int)) throw QrError('qr_state_shape');
      final value = BigInt.tryParse(v);
      if (value == null || value.isNegative || '$value' != v) throw QrError('qr_state_shape');
      // Height 0 is the genesis note alone, the first leaf of the tree ([qrOwnGenesisNote]).
      if (h < 0 || (h == 0 && pos != 0) || h > height || pos < 0 || pos >= probe.size || slot < 0 || slot > qrPrivateCodeSlots) throw QrError('qr_state_shape');
      if (spent != null && ((spent as int) <= h || spent > height)) throw QrError('qr_state_shape');
      final asset = qrHexBytes(raw['asset'], 48), d = qrHexBytes(raw['d'], 48), r = qrHexBytes(raw['r'], 32), rho = qrHexBytes(raw['rho'], 48);
      final memo = qrHexBytes(raw['memo']);
      // The note is the one its own fields, under this wallet's key, commit to.
      final cm = qrHexBytes(raw['cm'], 48);
      if (!qrSameBytes(qrNoteCommit(value: value, asset: asset, addr: qrOwnerTag(keys.nk, d), rho: rho, r: r), cm)) throw QrError('qr_state_note');
      final n = QrOwnNote(height: h, position: pos, cm: cm, value: value, asset: asset, d: d, r: r, rho: rho, nf: qrNullifier(keys.nk, rho), slot: slot, memo: memo)
        ..spentAt = spent as int?;
      // An unspent note's path leads from that commitment to the tree's root.
      if (spent == null) {
        bool reaches;
        try {
          reaches = qrSameBytes(qrPathRoot(cm, pos, probe.path(pos)), probe.root());
        } catch (_) {
          reaches = false;
        }
        if (!reaches) throw QrError('qr_state_tree');
      }
      if (!places.add(pos) || !nullifiers.add(_hex(n.nf))) throw QrError('qr_state_shape');
      notes.add(n);
      spentAt.add(n.spentAt);
    }
    final sizes = <int, int>{};
    for (final e in rawSizes.entries) {
      final at = int.tryParse('${e.key}');
      final size = e.value;
      if (at == null || '$at' != e.key || at < 0 || at > height || at % qrAnchorStep != 0 || size is! int || size < 0 || size > probe.size) {
        throw QrError('qr_state_shape');
      }
      sizes[at] = size;
    }
    // The anchor the next send proves under: its size is what Spendable counts up to.
    final anchor = qrNewestAnchor(height + 1);
    if (anchor != null && !sizes.containsKey(anchor)) throw QrError('qr_state_shape');
    // The light form: the two lengths, and none of the lists they stand for.
    final light = j.containsKey('creditCount');
    final creditCount = j['creditCount'], claimNullifierCount = j['claimNullifierCount'];
    if (light) {
      if (creditCount is! int || creditCount < 0 || claimNullifierCount is! int || claimNullifierCount < 0) throw QrError('qr_state_shape');
      if (j.containsKey('credits') || j.containsKey('shares') || j.containsKey('claimNullifiers')) throw QrError('qr_state_shape');
    } else if (j.containsKey('claimNullifierCount')) {
      throw QrError('qr_state_shape');
    }
    final credits = <QrScanCredit>[];
    final creditHeights = <int>[];
    final rawCredits = j['credits'];
    if (rawCredits != null) {
      if (rawCredits is! List) throw QrError('qr_state_shape');
      for (final raw in rawCredits) {
        if (raw is! Map) throw QrError('qr_state_shape');
        final pos = raw['position'], h = raw['height'], amt = raw['amount'];
        if (pos is! int || h is! int || amt is! String || pos < 0 || h < 1) throw QrError('qr_state_shape');
        final amount = BigInt.tryParse(amt);
        if (amount == null || amount.isNegative || '$amount' != amt) throw QrError('qr_state_shape');
        credits.add(QrScanCredit(qrHexBytes(raw['commitment'], 48), amount, pos));
        creditHeights.add(h);
      }
    }
    final claimProbe = QrNoteTree()..restore(claimTree);
    final claimSizes = <int, int>{0: 0};
    final rawClaimSizes = j['claimSizes'];
    if (rawClaimSizes != null) {
      if (rawClaimSizes is! Map) throw QrError('qr_state_shape');
      for (final e in rawClaimSizes.entries) {
        final at = int.tryParse('${e.key}');
        final size = e.value;
        if (at == null || '$at' != e.key || at < 0 || at > height || at % qrAnchorStep != 0 || size is! int || size < 0 || size > claimProbe.size) {
          throw QrError('qr_state_shape');
        }
        claimSizes[at] = size;
      }
    }
    final shares = <String, String>{};
    final shareSecrets = <String, String>{};
    final rawShares = j['shares'];
    if (rawShares != null) {
      if (rawShares is! List) throw QrError('qr_state_shape');
      final cks = qrClaimKeySecret(keys.sk), tag = qrClaimKeyTag(cks);
      for (final s in rawShares) {
        if (s is! Map) throw QrError('qr_state_shape');
        final cm = s['commitment'], nf = s['nullifier'], secret = s['secret'];
        if (cm is! String || nf is! String || !_hex48(cm) || !_hex48(nf)) throw QrError('qr_state_shape');
        // The secret is the one that makes this commitment under this wallet's claim tag, and
        // this nullifier under its claim key.
        if (secret is! String || !RegExp(r'^[0-9a-f]{64}$').hasMatch(secret)) throw QrError('qr_state_shape');
        final sec = qrHexBytes(secret, 32);
        if (qrHexOf(qrShareCommit(tag, sec)) != cm || qrHexOf(qrClaimNullifier(cks, sec)) != nf) throw QrError('qr_state_shape');
        shares[cm] = nf;
        shareSecrets[cm] = secret;
      }
    }
    // Kept in the file's order. This wallet writes the chain's order; an earlier one wrote the
    // list sorted. Either is sound for going back: see [QrWalletLedger.lightenOwn] and
    // [QrWalletLedger.restore] (test/qr_ledger_legacy_sorted_test.dart).
    final seen = <String>{};
    final rawSeen = j['claimNullifiers'];
    if (rawSeen != null) {
      if (rawSeen is! List) throw QrError('qr_state_shape');
      for (final n in rawSeen) {
        if (n is! String || !_hex48(n)) throw QrError('qr_state_shape');
        seen.add(n);
      }
    }
    // A frontier belongs to a kept size and is the tree of that size. A wallet file written
    // before frontiers were kept has none, and sends once new anchors come.
    final frontiers = <int, QrTreeFrontier>{};
    final rawFrontiers = j['frontiers'];
    if (rawFrontiers != null) {
      if (rawFrontiers is! Map) throw QrError('qr_state_shape');
      for (final e in rawFrontiers.entries) {
        final at = int.tryParse('${e.key}');
        if (at == null || '$at' != e.key || !sizes.containsKey(at)) throw QrError('qr_state_shape');
        final f = QrTreeFrontier.fromJson(e.value);
        if (f.size != sizes[at]) throw QrError('qr_state_shape');
        frontiers[at] = f;
      }
    }
    // The lock book is part of the form once a block is read: without it the wallet's lock tree
    // would not be the chain's. A file from before it was kept is read again from the start.
    final rawLocks = j['lockBook'];
    if (rawLocks == null && height > 0) throw QrError('qr_state_shape');
    final lockBook = rawLocks == null ? null : QrLockBookSnapshot.fromJson(rawLocks, keys);
    if (lockBook != null && lockBook.height != height) throw QrError('qr_state_shape');
    // The locks are left out with the notes, and only with them.
    if (lockBook != null && lockBook.light != bare) throw QrError('qr_state_shape');
    // The landings, when the file keeps them: each in order of block and place, naming notes of
    // the file made in its block and spent in it. A file written before they were kept has none:
    // it is read as it is, and its notes are shown without what only a landing says.
    final rawLandings = j['landings'];
    List<QrLanding>? landings;
    if (rawLandings != null) {
      if (rawLandings is! List || light) throw QrError('qr_state_shape');
      final byPos = {for (final n in notes) n.position: n};
      landings = [];
      for (final raw in rawLandings) {
        if (raw is! Map) throw QrError('qr_state_shape');
        final h = raw['h'], item = raw['item'], kind = raw['kind'], fee = raw['fee'], time = raw['timeMs'], made = raw['made'], spent = raw['spent'];
        if (h is! int || item is! int || kind is! int || time is! String || made is! List || spent is! List) throw QrError('qr_state_shape');
        if (h < 1 || h > height || item < 0 || kind < qrKindSpend || kind > qrKindReserve || (fee != null && fee is! String)) throw QrError('qr_state_shape');
        final last = landings.isEmpty ? null : landings.last;
        if (last != null && (last.height > h || (last.height == h && last.item >= item))) throw QrError('qr_state_shape');
        final timeMs = BigInt.tryParse(time);
        final levy = fee == null ? null : BigInt.tryParse(fee as String);
        if (timeMs == null || timeMs.isNegative || '$timeMs' != time || (fee != null && (levy == null || levy.isNegative || '$levy' != fee))) throw QrError('qr_state_shape');
        if (made.any((p) => p is! int || byPos[p]?.height != h) || spent.any((p) => p is! int || byPos[p]?.spentAt != h)) throw QrError('qr_state_shape');
        final mode = raw['mode'], pays = raw['pays'];
        if (pays != null && (pays is! String || !RegExp(r'^[0-9a-f]{96}$').hasMatch(pays))) throw QrError('qr_state_shape');
        if (mode != null && (mode is! int || kind != qrKindReserve || mode < 1 || mode > 3)) throw QrError('qr_state_shape');
        final digest = raw['digest'] == null ? null : qrHexBytes(raw['digest'], 48);
        landings.add(QrLanding(height: h, item: item, kind: kind, mode: mode as int?, digest: digest, fee: levy, timeMs: timeMs, made: made.cast<int>(), spent: spent.cast<int>(), pays: pays == null ? null : qrHexBytes(pays as String, 48)));
      }
    }
    if (light) {
      return QrLedgerSnapshot._(height, bare ? tree.bare() : tree, claimTree, notes, spentAt, sizes, null, null, claimSizes, const {}, null,
          creditCount: creditCount as int, claimNullifierCount: claimNullifierCount as int, noteCount: noteCount as int?)
        .._frontiers = frontiers
        .._locks = lockBook;
    }
    return QrLedgerSnapshot._(height, tree, claimTree, notes, spentAt, sizes, credits, creditHeights, claimSizes, shares, seen)
      .._frontiers = frontiers
      .._shareSecrets = shareSecrets
      .._locks = lockBook
      .._landings = landings;
  }
}


/// The text of the chain's mining credits, as the wallet file has them, made once for each run of [run] of
/// them: a ledger only adds to that list, or cuts its end off. A run whose credits are not the very ones its
/// text was made of is written again.
class QrCreditTexts {
  static const int run = 256;
  final List<({List<Object> of, String text})> _credits = [], _nullifiers = [];

  /// The pieces of the whole list.
  Iterable<String> of(List<QrScanCredit> credits, List<int> heights) => _list(_credits, credits,
      (i) => '{"commitment":"${qrHexOf(credits[i].commitment)}","amount":"${credits[i].amount}","position":${credits[i].position},"height":${heights[i]}}');

  /// The pieces of the chain's claim nullifiers, in the chain's order: kept as the credits are.
  Iterable<String> nullifiers(List<String> all) => _list(_nullifiers, all, (i) => '"${all[i]}"');

  static Iterable<String> _list(List<({List<Object> of, String text})> runs, List<Object> all, String Function(int i) one) sync* {
    yield '[';
    for (var k = 0, at = 0; at < all.length; k++, at += run) {
      if (at > 0) yield ',';
      yield _run(runs, k, at, at + run < all.length ? at + run : all.length, all, one);
    }
    yield ']';
  }

  static String _run(List<({List<Object> of, String text})> runs, int k, int at, int end, List<Object> all, String Function(int i) one) {
    if (k < runs.length) {
      final kept = runs[k];
      var same = kept.of.length == end - at;
      for (var i = at; same && i < end; i++) {
        same = identical(kept.of[i - at], all[i]);
      }
      if (same) return kept.text;
      runs.length = k;
    }
    final text = [for (var i = at; i < end; i++) one(i)].join(',');
    if (k == runs.length) runs.add((of: all.sublist(at, end), text: text));
    return text;
  }
}

/// The genesis allocation note, when it is this wallet's own (C-1237). Genesis names no
/// transaction, so no block body delivers that note and no scan finds it. The chain builds it
/// by rule from the pay code the network was given (crypto/qr/block.js genesisAllocation): rho
/// and r are hashes of the code, the value is the network's allocation. So the wallet builds
/// the same note for each pay code it can show (the main code, and the private codes of slots
/// 1 to 8) and, when the commitment is the one the network pins, holds it: height 0, position
/// 0, the first leaf of the tree. Null when `value` is null or zero (mainnet, a developer
/// chain) and when the commitment is no code's of this wallet.
QrOwnNote? qrOwnGenesisNote(QrWalletKeys keys, Uint8List genesisNote, BigInt? value) {
  if (value == null || value <= BigInt.zero) return null;
  for (var slot = 0; slot <= qrPrivateCodeSlots; slot++) {
    final code = slot == 0 ? qrMainPayCode(keys, addressIndex: 0) : qrPrivatePayCode(keys, slot);
    final tag = Uint8List.fromList([qrPayCodeVersion, ...code.addr, ...code.d, ...code.xPublic, ...code.hqcPublic]);
    final rho = qrH('genesisRho', [tag]);
    final r = Uint8List.fromList(qrH('genesisR', [tag]).sublist(0, 32));
    final cm = qrNoteCommit(value: value, asset: qrSheAsset, addr: code.addr, rho: rho, r: r);
    if (!_same(cm, genesisNote)) continue;
    return QrOwnNote(
      height: 0,
      position: 0,
      cm: cm,
      value: value,
      asset: qrSheAsset,
      d: code.d,
      r: r,
      rho: rho,
      nf: qrNullifier(keys.nk, rho),
      slot: slot,
      memo: Uint8List(0),
    );
  }
  return null;
}

// The sums and lists the screens read on every draw, each worked out the first time it is asked
// for and kept while the ledger stands still ([QrWalletLedger._now]).
class _Sums {
  BigInt? spendable;
  Map<int, BigInt>? spendableAt;
  BigInt? anchoring;
  BigInt? pending;
  BigInt? claimable;
  List<QrClaimableShare>? claimableShares;
  List<({int height, BigInt value, int confirmations})>? pendingByBlock;
  List<({int height, BigInt value, int confirmations, int blocksLeft})>? waitingByBlock;
  Map<String, List<QrOwnNote>>? byCm;
  Set<int>? spentPlaces;
}

/// The notes of one block to try with the wallet's delivery keys: the work of a block that grows
/// with the keys (one try of every key on every note, about a millisecond each on a desktop and
/// several on a phone), apart from the ledger so it can run off the UI isolate.
class QrOpenJob {
  QrOpenJob(this.height, this.slots, this.keys, this.cts);
  final int height;

  /// The slots tried, in order, and the keys of each.
  final List<int> slots;
  final List<QrDeliveryKeys> keys;
  final List<Uint8List> cts;
}

/// What [qrOpenNotes] found for a [QrOpenJob]: for each note, every slot whose key opens it and
/// what it holds (an empty list when none does). That the note is one of this wallet's is still
/// for the ledger to check (its commitment, [QrWalletLedger.addBlock]).
class QrBlockOpened {
  QrBlockOpened(this.job, this.got);

  /// The job it answers, as the ledger made it: [QrWalletLedger.addBlock] holds it against the
  /// block and the slots it tries now.
  final QrOpenJob job;

  /// For each note, every slot whose key opens its ciphertext, in the order of the slots.
  final List<List<(int, QrOpenedNote)>> got;
}

/// Try every key of `job` on every note of it.
QrBlockOpened qrOpenNotes(QrOpenJob job) => QrBlockOpened(job, [
      for (final ct in job.cts)
        [
          for (var i = 0; i < job.slots.length; i++)
            if (qrOpenNote(job.keys[i], ct) case final got?) (job.slots[i], got),
        ],
    ]);

class QrWalletLedger {
  /// reserve: the network's Reserve clock (the developer network's unless given). A wallet on
  /// another clock than its chain's refuses the first block that makes a lock (scan_lock_root).
  /// genesisValue: what the network's genesis note holds, null when it has no allocation.
  ///
  /// book: the network's book, which the digest naming each transaction is over ([QrLanding]);
  /// without it a landing names no digest.
  QrWalletLedger({required this.keys, required this.codes, Uint8List? genesisNote, BigInt? genesisValue, QrReserveNet reserve = qrReserveRegtest, this.book})
      : locks = QrLockBook(reserve) {
    // The genesis commitment, before block 1, so this tree matches the chain's note root.
    if (genesisNote != null) {
      // The holder of the genesis pay code holds that note from the start ([qrOwnGenesisNote]),
      // and the tree keeps its path as it does for every note of this wallet.
      final own = qrOwnGenesisNote(keys, genesisNote, genesisValue);
      tree.append(genesisNote, mark: own != null);
      if (own != null) {
        notes.add(own);
        _byNf[_hex(own.nf)] = own;
      }
    }
    // The tree at the first anchor: one leaf, or none on a chain with no genesis note.
    _sizes[0] = tree.size;
    _frontiers[0] = tree.frontier();
    _first = snapshot();
    _tried = codes.wanted;
  }

  // This ledger before block 1, to read the chain again from ([startAgain]).
  late final QrLedgerSnapshot _first;

  // The private code slots whose keys were tried on every block this ledger has read, from the
  // wallet's birth. Null when that is not known: a wallet file from before the wallet kept it,
  // whose record of its codes says what was to be tried, not what was.
  Set<int>? _tried;

  /// Whether every block read was tried with every key the wallet is to try now
  /// (QrPrivateCodes.wanted). When not, a note of this wallet may be in a block read and not in
  /// [notes]: no sum of this ledger is whole, and the chain is read again ([startAgain]).
  bool get codesWhole => _tried?.containsAll(codes.wanted) ?? false;

  /// What the wallet file keeps of [codesWhole]: the slots tried on every block read.
  List<int>? get triedJson => _tried == null ? null : (_tried!.toList()..sort());

  /// Take [triedJson] back from a wallet file, for the state just restored from that file.
  /// Anything that is not that list (a file from before it was kept) leaves it not known.
  void triedFrom(Object? saved) {
    _tried = null;
    if (saved is! List || saved.any((k) => k is! int || k < 1 || k > qrPrivateCodeSlots)) return;
    _tried = saved.cast<int>().toSet();
  }

  /// Back to before block 1, to read the chain again with every key the wallet is to try now.
  /// The mined shares brought in by hand stay ([restore]); everything else comes from the
  /// blocks again.
  void startAgain() {
    restore(_first);
    codes.fromBirth();
    _tried = codes.wanted;
  }

  /// Keep the mined shares a wallet file holds (the `shares` list of its ledger, as [toJson]
  /// writes it), for a wallet that reads its chain again: they are the user's, and no chain
  /// read gives them back. The file was refused, so nothing else in it is read, and each share
  /// is checked for itself as [importMinedShares] checks one: a share that is not this
  /// wallet's is left out.
  void keepShares(Object? savedLedger) {
    final raw = savedLedger is Map ? savedLedger['shares'] : null;
    if (raw is! List) return;
    for (final s in raw) {
      if (s is! Map) continue;
      final secret = s['secret'], commitment = s['commitment'];
      if (secret is! String || commitment is! String) continue;
      try {
        importMinedShares('${jsonEncode({'s': secret, 'commitment': commitment})}\n');
      } on QrError {
        continue;
      }
    }
  }

  final QrWalletKeys keys;
  final QrPrivateCodes codes;
  final Uint8List? book;
  final QrNoteTree tree = QrNoteTree();
  final QrNoteTree claimTree = QrNoteTree();

  /// The chain's lock tree and this wallet's locks in it.
  final QrLockBook locks;

  /// What this wallet has locked: its live locks, each one unit.
  BigInt get locked => locks.live.fold(BigInt.zero, (s, l) => s + l.value);

  final List<QrOwnNote> notes = [];

  /// The transactions of the blocks read that made or spent a note of this wallet, in the
  /// chain's order ([QrLanding]).
  final List<QrLanding> landings = [];

  /// Moves on every block read and every state gone back to: what is built from [notes] and
  /// [landings] (the Shearview History rows) is kept until it moves.
  int revision = 0;

  /// Moves when a shares file was taken in: with [revision], everything the figures are made of.
  int shareRevision = 0;

  // The kept sums. They are let go before anything they are made of changes ([addBlock],
  // [restore] and [importMinedShares] are the only places, and none of them waits in the middle),
  // so what is read next is worked out again. They also stand only for the state they were made
  // at.
  _Sums? _sums;
  (int, int, int, int, int)? _sumsAt;
  void _sumsDirty() => _sums = null;
  _Sums get _now {
    final at = (revision, shareRevision, height, notes.length, claimTree.size);
    final kept = _sums;
    if (kept != null && _sumsAt == at) return kept;
    _sumsAt = at;
    return _sums = _Sums();
  }

  final List<QrScanCredit> _credits = [];
  final List<int> _creditHeights = [];

  /// What [QrLedgerSnapshot.text] writes this ledger's credits with.
  final QrCreditTexts creditTexts = QrCreditTexts();
  final Map<int, int> _claimSizes = {0: 0};

  // The root (hex) of the claim tree by its size, after each block with a credit, as far back as a claim's
  // anchor reaches: the one the block names, checked as the block was read. In memory only.
  final Map<int, String> _claimRoots = {};

  /// The sizes of the claim tree that a claim the wallet built names: the root of each is kept as long as it
  /// is listed here, so a claim known to be dead on this chain stays so ([claimRootStands]).
  Set<int> claimSizesNamed = const {};
  final Map<String, String> _shareByCommitment = {};
  final Map<String, String> _shareSecrets = {};
  final Set<String> _seenClaimNullifiers = {};
  final Map<String, QrOwnNote> _byNf = {};
  // The tree's size after each block at a multiple of 8, as far back as an anchor reaches.
  final Map<int, int> _sizes = {0: 0};
  final Map<int, QrTreeFrontier> _frontiers = {};
  final Map<int, QrDeliveryKeys> _keys = {};

  /// The last block read.
  int height = 0;

  QrDeliveryKeys _deliveryKeys(int slot) => _keys.putIfAbsent(slot, () => qrDeliveryKeys(keys.seed, slot));

  /// The notes of the next block as a node served it, to try ahead of [addBlock] ([qrOpenNotes]).
  /// Null when it is not the next block, holds no note, or is not the block its checked header
  /// names (addBlock then says why): the block is held against the header, the note tree, the
  /// claim tree and the lock tree here first, as addBlock holds it, and nothing is changed. No
  /// key is tried on notes a node only made up.
  QrOpenJob? openJob(int height, Uint8List header, Object? served) {
    if (height != this.height + 1) return null;
    List<Uint8List>? cts;
    qrScanBlock(header, served, tree, claimTree, lockRoot: (items) => locks.rootWith(locks.plan(height, items, keys)), pick: (blockNotes) {
      cts = [for (final n in blockNotes) n.ct];
      // The check ends here: a refusal leaves both trees as they were (qrScanBlock).
      throw QrError('qr_ledger_dry');
    });
    final found = cts;
    if (found == null || found.isEmpty) return null;
    final slots = codes.scanSlots(height);
    return QrOpenJob(height, slots, [for (final s in slots) _deliveryKeys(s)], found);
  }

  /// Read the block at `height` (the next one) from its checked header and its scan-only body as
  /// qrWireDecode gives it. A block that does not hold is refused with its reason, and nothing
  /// changes.
  ///
  /// `opened`: the block's notes as [qrOpenNotes] tried them for [openJob] of this block, when
  /// that was done ahead (off the UI isolate). It is used only when it is of this block, these
  /// notes and the slots tried now; else every key is tried here.
  QrScanResult addBlock(int height, Uint8List header, Object? served, {QrBlockOpened? opened}) {
    if (height != this.height + 1) throw QrError('qr_ledger_height');
    _sumsDirty();
    final found = <int, (QrOpenedNote, Uint8List, int)>{};
    var spent = <Uint8List>[];
    var rhos = <Uint8List>[];
    var items = const <Object?>[];
    var parts = const <QrTxSpends>[];
    QrLockPlan? lockPlan;
    List<int>? scanned;
    final r = qrScanBlock(header, served, tree, claimTree, lockRoot: (items) {
      lockPlan = locks.plan(height, items, keys);
      return locks.rootWith(lockPlan!);
    }, pick: (blockNotes) {
      items = ((served as Map)['body'] as Map)['items'] as List<Object?>;
      parts = qrPrunedTxSpends(items);
      spent = [for (final p in parts) ...p.spent];
      rhos = [for (final p in parts) ...p.rhos];
      if (rhos.length != blockNotes.length) throw QrError('qr_ledger_rhos');
      // A chain takes each nullifier once (crypto/qr/ledger.js double_spend), and so makes each note once.
      // A block that shows one twice is refused, whoever's it is. What an earlier block had is counted
      // once, as that block had it, and the block is read: a node may not see by what the wallet does
      // whose coin a block names.
      final shown = <String>{};
      for (final nf in [...spent, ...qrPrunedClaimNullifiers(items)]) {
        if (!shown.add(_hex(nf))) throw QrError('qr_shown_again');
      }
      final made = <String>{};
      final slots = codes.scanSlots(height);
      scanned = slots;
      final ahead = opened != null &&
          opened.job.height == height &&
          _sameList(opened.job.slots, slots) &&
          opened.job.cts.length == blockNotes.length &&
          [for (var k = 0; k < blockNotes.length; k++) k].every((k) => identical(opened.job.cts[k], blockNotes[k].ct) || _same(opened.job.cts[k], blockNotes[k].ct));
      for (var k = 0; k < blockNotes.length; k++) {
        final tries = ahead
            ? opened.got[k]
            : [
                for (final slot in slots)
                  if (qrOpenNote(_deliveryKeys(slot), blockNotes[k].ct) case final got?) (slot, got),
              ];
        for (final (slot, got) in tries) {
          final counts = qrNoteCounts(blockNotes[k].cm, value: got.value, asset: got.asset, addr: qrOwnerTag(keys.nk, got.d), rho: rhos[k], r: got.r);
          if (!counts) continue;
          final name = _hex(qrNullifier(keys.nk, rhos[k]));
          if (made.add(name) && !_byNf.containsKey(name)) found[k] = (got, rhos[k], slot);
          break;
        }
      }
      return found.keys.toSet();
    });
    if (!r.ok) return r;
    locks.apply(lockPlan!);
    // A slot not tried on this block is from here on not one tried on every block.
    if (height >= codes.birth) _tried = _tried?.intersection({...?scanned});
    // The transactions that spend a note of this wallet, by their place in the block.
    final spentBy = <int, List<int>>{};
    for (var i = 0; i < parts.length; i++) {
      for (final nf in parts[i].spent) {
        final own = _byNf[_hex(nf)];
        if (own != null && own.spentAt == null) (spentBy[i] ??= []).add(own.position);
      }
    }
    for (final nf in spent) {
      _byNf[_hex(nf)]?.spentAt ??= height;
    }
    for (final MapEntry(key: k, value: (got, rho, slot)) in found.entries) {
      // A note on a private code says the code was made: it is listed (QrPrivateCodes.found).
      codes.found(slot);
      final n = r.notes[k];
      final own = QrOwnNote(
        height: height,
        position: n.position,
        cm: n.cm,
        value: got.value,
        asset: got.asset,
        d: got.d,
        r: got.r,
        rho: rho,
        nf: qrNullifier(keys.nk, rho),
        slot: slot,
        memo: got.memo,
      );
      notes.add(own);
      _byNf[_hex(own.nf)] = own;
    }
    _land(height, header, items, spentBy, {for (final k in found.keys) k: r.notes[k]});
    for (final c in r.credits) {
      _credits.add(c);
      _creditHeights.add(height);
    }
    keepClaimRuns();
    if (r.credits.isNotEmpty) _claimRoots[claimTree.size] = _hex(((served as Map)['template'] as Map)['claimRoot'] as Uint8List);
    for (final nf in r.claimNullifiers) {
      _seenClaimNullifiers.add(_hex(nf));
    }
    this.height = height;
    revision++;
    if (height % qrAnchorStep == 0) {
      _sizes[height] = tree.size;
      _sizes.removeWhere((h, _) => h != 0 && height - h > qrAnchorMaxDepth + qrAnchorStep);
      _frontiers[height] = tree.frontier();
      _frontiers.removeWhere((h, _) => !_sizes.containsKey(h));
      _claimSizes[height] = claimTree.size;
      _claimSizes.removeWhere((h, _) => h != 0 && height - h > qrAnchorMaxDepth + qrAnchorStep);
      // A root is an anchor until 73 blocks past the block before the next credit.
      _claimRoots.removeWhere((size, _) =>
          !claimSizesNamed.contains(size) && size < _creditHeights.length && height - _creditHeights[size] > qrAnchorMaxDepth + qrAnchorStep);
    }
    return r;
  }

  // The landings of a block read: one for each transaction that made or spent a note of this
  // wallet. What a landing names that cannot be read leaves that part unknown; it never refuses
  // a block the scan took.
  void _land(int height, Uint8List header, List<Object?> items, Map<int, List<int>> spentBy, Map<int, QrScanNote> made) {
    final madeBy = <int, List<int>>{};
    for (final n in made.values) {
      (madeBy[n.at] ??= []).add(n.position);
    }
    final at = {...spentBy.keys, ...madeBy.keys}.toList()..sort();
    if (at.isEmpty) return;
    final timeMs = qrDecodeHeader(header).timeMs;
    for (final i in at) {
      final item = items[i];
      Uint8List? digest;
      BigInt? fee;
      int? mode;
      try {
        digest = book == null ? null : qrItemDigest(item, book!);
      } on QrError {
        digest = null;
      }
      try {
        mode = qrItemMode(item);
      } on QrError {
        mode = null;
      }
      try {
        fee = qrItemFee(item);
      } on QrError {
        fee = null;
      }
      landings.add(QrLanding(
        height: height,
        item: i,
        kind: (item as Map)['kind'] as int,
        mode: mode,
        digest: digest,
        fee: fee,
        timeMs: timeMs,
        made: madeBy[i] ?? const [],
        spent: spentBy[i] ?? const [],
        pays: item['kind'] == qrKindSpend && spentBy[i] != null ? qrPrunedTxNotes([item]).single.first.cm : null,
      ));
    }
  }

  /// Read the miner's shares file (one JSON line a share). A line that is not that record, or a
  /// commitment that is not this wallet's claim tag with that secret, is refused and nothing from
  /// this text is kept. The commitment, its claim nullifier and the secret are kept in the wallet
  /// file: a claim of the share's credit is proved with the secret.
  void importMinedShares(String text) => takeMinedShares(qrCheckMinedShares(qrClaimKeySecret(keys.sk), text));

  /// Take in what [qrCheckMinedShares] found to be this wallet's, all of it at once.
  void takeMinedShares(QrCheckedShares shares) {
    _sumsDirty();
    _shareByCommitment.addAll(shares.nullifiers);
    _shareSecrets.addAll(shares.secrets);
    shareRevision++;
  }

  /// The secret of the share with this commitment, when the wallet read it from a shares file.
  Uint8List? shareSecret(Uint8List commitment) {
    final s = _shareSecrets[_hex(commitment)];
    return s == null ? null : qrHexBytes(s, 32);
  }

  /// The claim tree as the last block read left it: its size, its root, and the path of each of
  /// `positions` in it. This is what a claim proves its shares under: a claim's anchor may be the
  /// claim-tree root any of the last 73 blocks left, from the block before it on (ledger.js
  /// freshHeights), so the tip's own root is one the next block takes. The paths are made from the
  /// credits the wallet read from the chain, each leaf in its place, with the finished nodes kept
  /// from block to block ([keepClaimRuns]); every one must lead to the root of the ledger's own
  /// claim tree. Null before the first block is read.
  ({int size, Uint8List root, Map<int, List<Uint8List>> paths})? claimAnchorPaths(Iterable<int> positions) {
    if (height < 1) return null;
    final size = claimTree.size;
    if (_credits.length < size) throw QrError('qr_claim_tree');
    final want = positions.toSet();
    if (want.any((p) => p < 0 || p >= size)) throw QrError('qr_tree_index');
    keepClaimRuns();
    final root = claimTree.root();
    final paths = <int, List<Uint8List>>{};
    for (final p in want) {
      final from = p - p % QrTreeRuns.leaves;
      final run = _claimLeaves(from, min(from + QrTreeRuns.leaves, size));
      final path = _claimRuns.path(claimTree, p, run);
      if (!_same(qrPathRoot(run[p - from], p, path), root)) throw QrError('qr_claim_tree');
      paths[p] = path;
    }
    return (size: size, root: root, paths: paths);
  }

  // The leaves of the claim tree from `from` up to `to`, from the credits read, each in its place.
  List<Uint8List> _claimLeaves(int from, int to) => [
        for (var i = from; i < to; i++)
          if (_credits[i].position == i) qrClaimLeaf(_credits[i].commitment, _credits[i].amount) else throw QrError('qr_claim_tree'),
      ];

  final QrTreeRuns _claimRuns = QrTreeRuns();
  @visibleForTesting
  QrTreeRuns get debugClaimRuns => _claimRuns;

  /// Takes the runs of the claim tree finished since into [_claimRuns]: all of them once, as the wallet is opened
  /// (off the UI isolate), and a few with each block.
  void keepClaimRuns() {
    final size = min(claimTree.size, _credits.length);
    for (var at = _claimRuns.size; at + QrTreeRuns.leaves <= size; at += QrTreeRuns.leaves) {
      _claimRuns.add(_claimLeaves(at, at + QrTreeRuns.leaves));
    }
  }

  /// Credits this wallet holds the share secret for, in the claim tree as the last block read
  /// left it (a claim's anchor may be any of the last 73 blocks, ledger.js: a share credited in
  /// a block is claimed in the next), and that a later block has not already collected. Read by
  /// the UI: the sum of [claimableShares], kept as they are.
  BigInt get claimable => _now.claimable ??= claimableShares.fold<BigInt>(BigInt.zero, (sum, s) => sum + s.amount);

  /// The shares [claimable] counts, one by one, in the order the chain credited them: those in
  /// the claim tree as the last block read left it (a claim's anchor may be any of the last 73
  /// blocks, ledger.js). One pass over the credits for each state of the ledger, then kept.
  List<QrClaimableShare> get claimableShares => _now.claimableShares ??= List.unmodifiable(_claimableShares());

  /// How many credits the claim list made text of (tests read it).
  @visibleForTesting
  static int debugClaimTexts = 0;

  List<QrClaimableShare> _claimableShares() {
    final held = claimTree.size;
    final out = <QrClaimableShare>[];
    // The chain's credits are all looked at at every change, and nearly all are another miner's: those are told
    // apart by their first six bytes, with no text made of them.
    final own = {for (final cm in _shareByCommitment.keys) int.parse(cm.substring(0, 12), radix: 16)};
    for (var i = 0; i < _credits.length; i++) {
      final c = _credits[i];
      final b = c.commitment;
      if (!own.contains(b[0] << 40 | b[1] << 32 | b[2] << 24 | b[3] << 16 | b[4] << 8 | b[5])) continue;
      debugClaimTexts += 1;
      final nf = _shareByCommitment[_hex(c.commitment)];
      if (nf == null || _seenClaimNullifiers.contains(nf)) continue;
      if (c.position < held) out.add(QrClaimableShare(commitment: c.commitment, amount: c.amount, position: c.position, height: _creditHeights[i]));
    }
    return out;
  }

  /// The shares to claim now by the wallet's claim rule, oldest first, or null when it waits.
  List<QrClaimableShare>? claimDue() => qrClaimDue(held: claimableShares, height: height);

  /// This ledger's state now. `light`: the form to go back to from a later block of this same
  /// chain ([QrLedgerSnapshot]); it copies none of the lists that grow with the chain, and none of
  /// the wallet's notes and locks.
  QrLedgerSnapshot snapshot({bool light = false}) => _snapshot(light: light);

  /// The state as it is now, only to be written ([QrLedgerSnapshot.text]): the chain's nullifiers are taken as
  /// a list, which costs a fraction of a set of them. Not to be gone back to.
  QrLedgerSnapshot toWrite() => _snapshot(light: false, seen: const {}).._nullifiers = _seenClaimNullifiers.toList();

  QrLedgerSnapshot _snapshot({required bool light, Set<String>? seen}) => light
      ? (QrLedgerSnapshot._(
          height,
          tree.bareNow(),
          claimTree.snapshot(),
          const [],
          const [],
          Map.of(_sizes),
          null,
          null,
          Map.of(_claimSizes),
          const {},
          null,
          creditCount: _credits.length,
          claimNullifierCount: _seenClaimNullifiers.length,
          noteCount: notes.length,
        )
        .._frontiers = Map.of(_frontiers)
        .._locks = locks.snapshot(light: true))
      : (QrLedgerSnapshot._(
          height,
          tree.snapshot(),
          claimTree.snapshot(),
          List.of(notes),
          [for (final n in notes) n.spentAt],
          Map.of(_sizes),
          List.of(_credits),
          List.of(_creditHeights),
          Map.of(_claimSizes),
          Map.of(_shareByCommitment),
          // In the chain's order: an earlier state is the first part of it.
          seen ?? Set.of(_seenClaimNullifiers),
        )
        .._frontiers = Map.of(_frontiers)
        .._shareSecrets = Map.of(_shareSecrets)
        .._claimRoots = Map.of(_claimRoots)
        .._locks = locks.snapshot()
        .._landings = List.of(landings));

  /// Whether a light state is an earlier block of the chain this ledger has read: its block is
  /// not above this one, this ledger's credits up to that block are as many as it counted, and
  /// it counted no more claim nullifiers than this ledger has seen. A whole state always holds.
  bool holds(QrLedgerSnapshot s) {
    if (!s.light) return true;
    final n = s.creditCount;
    if (s.height > height || n > _credits.length || s.claimNullifierCount > _seenClaimNullifiers.length) return false;
    if (n > 0 && _creditHeights[n - 1] > s.height) return false;
    if (n < _credits.length && _creditHeights[n] <= s.height) return false;
    if (s.holdsNotes) return true;
    // As many notes up to that block, and the path kept of each that was unspent there.
    if (s._tree.size > tree.size) return false;
    final then = _notesAt(s.height).toList();
    if (then.length != s.noteCount) return false;
    if (!then.every((n) => n.position < s._tree.size && ((n.spentAt != null && n.spentAt! <= s.height) || tree.keeps(n.position)))) return false;
    final book = s._locks;
    return book == null || locks.holds(book);
  }

  // This ledger's notes as its chain had them at block `h`: they stand in the order of their blocks.
  Iterable<QrOwnNote> _notesAt(int h) => notes.takeWhile((n) => n.height <= h);

  /// Proves the two trees of a state without its notes: as the paths of its own notes and locks proved them when
  /// it still held them, with this ledger's. Refused as they were (qr_state_tree, qr_state_lock).
  void proveTrees(QrLedgerSnapshot s) {
    if (s.holdsNotes) return; // its own were proved as it was read
    final live = _notesAt(s.height).where((n) => (n.spentAt == null || n.spentAt! > s.height) && tree.keeps(n.position));
    if (live.isNotEmpty) {
      final last = live.reduce((a, b) => b.position > a.position ? b : a);
      if (!tree.standsOn(s._tree, last.position, last.cm)) throw QrError('qr_state_tree');
    }
    final book = s._locks;
    if (book != null && !locks.standsOn(book, keys.nk)) throw QrError('qr_state_lock');
  }

  // Whether going back to `s` without its notes gives exactly the notes, the spends, the paths and
  // the locks it holds.
  bool _givesNotes(QrLedgerSnapshot s) {
    if (!holds(s._bare())) return false;
    final then = _notesAt(s.height).toList();
    for (var i = 0; i < then.length; i++) {
      final a = then[i], b = s._notes[i];
      final spent = a.spentAt != null && a.spentAt! <= s.height ? a.spentAt : null;
      if (a.height != b.height || a.position != b.position || !_same(a.cm, b.cm) || !_same(a.nf, b.nf) || spent != s._spentAt[i]) return false;
      if (spent == null && !tree.cutKeeps(a.position, s._tree)) return false;
    }
    final book = s._locks;
    return book == null || locks.gives(book);
  }

  /// A state of an earlier block of this ledger's chain, in its light form; the state itself when
  /// it is that already, or when its lists are not the first part of this ledger's (it is then
  /// kept whole, and still restores). Its notes, paths and locks are left out only when this
  /// ledger gives back exactly those: a published wallet dropped the path of a note spent 1,000
  /// blocks deep while a kept state could still be from before the spend, and such a state keeps
  /// its own notes until it is too old to be kept.
  ///
  /// A wallet file an earlier wallet wrote has its claim nullifiers sorted, in the ledger and in
  /// each state. Such a state is made light only when its nullifiers are exactly the first ones
  /// of the ledger's list as it stands (they are then the smallest of every later state too,
  /// so they stay first after a whole state is restored). Any other stays whole. And a light
  /// state this wallet makes later counts every nullifier of the file, which all stand first in
  /// the list whatever their order, followed by the chain's own order. So the first
  /// `claimNullifierCount` of the list are that block's nullifiers in every case.
  QrLedgerSnapshot lightenOwn(QrLedgerSnapshot s) {
    if (!s.holdsNotes) return s;
    if (s.light) return holds(s) && _givesNotes(s) ? s._bare() : s;
    final light = s.lighten();
    if (!holds(light)) return s;
    for (var i = 0; i < light.creditCount; i++) {
      if (!_same(_credits[i].commitment, s._credits![i].commitment) || _credits[i].amount != s._credits[i].amount || _creditHeights[i] != s._creditHeights![i]) return s;
    }
    var i = 0;
    for (final nf in _seenClaimNullifiers) {
      if (i == light.claimNullifierCount) break;
      if (!s._seenClaimNullifiers!.contains(nf)) return s;
      i++;
    }
    return _givesNotes(light) ? light._bare() : light;
  }

  /// Go back to a saved state: its notes, spent where it had them spent. A whole state may be
  /// earlier or later than this one, or of another branch. A light state is an earlier block of
  /// the chain this ledger has read, and anything else is refused (qr_ledger_snapshot) with
  /// nothing changed.
  void restore(QrLedgerSnapshot s) {
    if (!holds(s)) throw QrError('qr_ledger_snapshot');
    _sumsDirty();
    if (s.holdsNotes) {
      tree.restore(s._tree);
    } else {
      tree.cut(s._tree);
    }
    claimTree.restore(s._claimTree);
    if (s.light) {
      // The chain's lists up to that block are the first part of this ledger's own.
      _credits.removeRange(s.creditCount, _credits.length);
      _creditHeights.removeRange(s.creditCount, _creditHeights.length);
      _claimRuns.cut(min(s.creditCount, claimTree.size));
      _claimRoots.removeWhere((size, _) => size > s.creditCount);
      final seen = _seenClaimNullifiers.take(s.claimNullifierCount).toList();
      _seenClaimNullifiers
        ..clear()
        ..addAll(seen);
    } else {
      // The kept nodes of the claim tree stay as far as both lists have the very same credits: another branch's
      // are other ones. After a change of branch that failed that is all but the last few.
      final back = s._credits!;
      var same = 0;
      while (same < _credits.length && same < back.length && identical(_credits[same], back[same])) {
        same++;
      }
      _claimRuns.cut(same);
      _credits
        ..clear()
        ..addAll(back);
      _creditHeights
        ..clear()
        ..addAll(s._creditHeights!);
      _claimRoots
        ..clear()
        ..addAll(s._claimRoots ?? const {});
      _seenClaimNullifiers
        ..clear()
        ..addAll(s._seenClaimNullifiers!);
    }
    _claimSizes
      ..clear()
      ..addAll(s._claimSizes);
    // The shares a wallet was given are the user's, not the chain's: a state saved before a
    // shares file was read does not take them away (a reorg would lose them for good). A share
    // names its own nullifier and secret, so the two sets never disagree. (A light state holds
    // none.)
    _shareByCommitment.addAll(s._shares);
    _shareSecrets.addAll(s._shareSecrets);
    if (s.holdsNotes) {
      notes
        ..clear()
        ..addAll(s._notes);
      for (var i = 0; i < notes.length; i++) {
        notes[i].spentAt = s._spentAt[i];
      }
    } else {
      // The notes made after that block go; one spent after it is unspent there.
      notes.removeRange(s.noteCount!, notes.length);
      for (final n in notes) {
        if (n.spentAt != null && n.spentAt! > s.height) n.spentAt = null;
      }
    }
    _byNf
      ..clear()
      ..addAll({for (final n in notes) _hex(n.nf): n});
    _sizes
      ..clear()
      ..addAll(s._sizes);
    _frontiers
      ..clear()
      ..addAll(s._frontiers);
    locks.restore(s._locks ?? QrLockBook(locks.net).snapshot());
    // A light state is an earlier block of this chain: the landings up to it are the first part
    // of the ledger's own. A whole state has its own, or none when its file kept none.
    if (s.light) {
      landings.removeWhere((l) => l.height > s.height);
    } else {
      landings
        ..clear()
        ..addAll(s._landings ?? const []);
    }
    height = s.height;
    revision++;
  }

  /// What a send in the next block can use: the unspent SHE notes the newest anchor holds.
  /// The note tree as the newest anchor the next block may use has it: what a send proves its
  /// notes under. Null when no anchor is allowed yet, or this wallet did not keep that one.
  QrTreeFrontier? get spendAnchor {
    final h = qrNewestAnchor(height + 1);
    return h == null ? null : _frontiers[h];
  }

  /// What a send, a lock or a merge built now is under; with `mode`, that Reserve action.
  QrAnchorHold spendHold({String? mode}) {
    final anchor = qrNewestAnchor(height + 1) ?? 0;
    return QrAnchorHold(
        at: height,
        anchor: anchor,
        size: _sizes[anchor],
        lockSize: mode == null ? null : locks.anchorSizes[anchor],
        voteIn: mode == 'vote' ? locks.voteEpoch : null,
        withdrawIn: mode == 'withdraw' ? locks.nextEpoch : null);
  }

  /// What a claim of mined credit built now is under: the claim tree as the last block left it.
  QrAnchorHold claimHold() => QrAnchorHold(at: height, anchor: height, size: claimTree.size, claim: true, root: _hex(claimTree.root()));

  /// Whether the chain read has the claim tree a claim built under `hold` names: a node knows a claim's
  /// anchor by its root (crypto/qr/ledger.js claimAnchorKnown), so on another branch the claim can be mined
  /// just as long as a block of that branch left the same root. A root not known counts as the same.
  bool claimRootStands(QrAnchorHold hold) {
    final size = hold.size;
    if (!hold.claim || size == null || size == 0) return true;
    if (size > _credits.length) return false;
    // A block with credits on both sides of that size: no block left a tree of it.
    if (size < _credits.length && _creditHeights[size - 1] == _creditHeights[size]) return false;
    final root = hold.root, here = claimRootAt(size);
    return root == null || here == null || root == here;
  }

  /// The root (hex) of the claim tree of `size` credits on the chain read, or null when it is not known.
  String? claimRootAt(int size) => size == claimTree.size ? _hex(claimTree.root()) : _claimRoots[size];

  /// `root` is the claim tree's of `size` credits on the chain read: as [claimRootAt] had it when the
  /// wallet file was written.
  void knowClaimRoot(int size, String root) {
    if (size > 0 && size <= _credits.length) _claimRoots.putIfAbsent(size, () => root);
  }

  /// `h` with its anchor and the size of its tree filled in, when the wallet file did not say: the
  /// newest anchor it can have been under, and the size there (or at the first anchor after it that
  /// this wallet still has: later than the truth at worst).
  QrAnchorHold filled(QrAnchorHold h) {
    if (h.claim || (h.anchor != null && h.size != null)) return h;
    final anchor = h.anchor ?? h.at + 1 - qrAnchorMinDepth;
    final kept = _sizes.keys.toList()..sort();
    final own = kept.where((k) => k <= anchor && anchor - k < qrAnchorStep);
    final after = kept.where((k) => k > anchor);
    final from = own.isNotEmpty ? own.last : (after.isEmpty ? null : after.first);
    return QrAnchorHold(at: h.at, anchor: anchor, size: from == null ? tree.size : _sizes[from], lockSize: h.lockSize, voteIn: h.voteIn, withdrawIn: h.withdrawIn);
  }

  /// The last block that can hold a transaction built under `hold`, as far as the blocks read tell: 73
  /// past the last anchor with the root it names, for the node looks for that root among the anchors a
  /// block may use (crypto/qr/ledger.js anchorKnown, lockAnchorKnown, claimAnchorKnown). `settled`: an
  /// anchor with another root has been read, so it moves no more; until then each new anchor with the
  /// same root moves it on. An anchor this wallet does not have counts as one with the same root. A
  /// Reserve action needs both its roots, and a vote its ballot, a withdrawal its epoch: the soonest of
  /// these ends it.
  ({int block, bool settled}) lastMinable(QrAnchorHold hold) {
    final by = _lastUnderAnchors(hold);
    final vote = hold.voteIn, leave = hold.withdrawIn;
    final end = vote != null ? locks.lastVoteBlock(vote) : (leave != null ? locks.lastBlockOf(leave) : null);
    return end != null && end < by.block ? (block: end, settled: true) : by;
  }

  ({int block, bool settled}) _lastUnderAnchors(QrAnchorHold hold) {
    final h = filled(hold);
    final anchor = h.anchor ?? h.at, size = h.size;
    if (h.claim) {
      // The first credit past the tree it names came in the block that changed the root.
      final changed = size == null ? anchor + 1 : (size < _creditHeights.length ? _creditHeights[size] : null);
      return (block: qrLastMinable(max(anchor, changed == null ? height : changed - 1)), settled: changed != null);
    }
    ({int block, bool settled}) under(int size, Map<int, int> sizes) {
      int? changed;
      for (final e in sizes.entries) {
        if (e.key > anchor && e.value != size && (changed == null || e.key < changed)) changed = e.key;
      }
      final last = changed == null ? height ~/ qrAnchorStep * qrAnchorStep : changed - qrAnchorStep;
      return (block: qrLastMinable(max(anchor, last)), settled: changed != null);
    }

    final notes = under(size!, _sizes);
    if (h.lockSize == null) return notes;
    final lock = under(h.lockSize!, locks.anchorSizes);
    if (notes.block == lock.block) return (block: notes.block, settled: notes.settled || lock.settled);
    return notes.block < lock.block ? notes : lock;
  }

  BigInt get spendable => _now.spendable ??= spendableOf(qrSheAsset);

  /// The same sum for any asset: the unspent notes of that asset tag the newest anchor holds. A
  /// token's balance in the launchpad (R167) is this, so it is the chain's as Spendable is (C-519).
  /// `exclude`: places in the tree to leave out, the notes a send on its way holds.
  BigInt spendableOf(Uint8List asset, {Set<int> exclude = const {}}) {
    final h = qrNewestAnchor(height + 1);
    final held = h == null ? 0 : _sizes[h]!;
    var sum = BigInt.zero;
    for (final n in notes) {
      if (n.spentAt == null && n.position < held && !exclude.contains(n.position) && _same(n.asset, asset)) sum += n.value;
    }
    return sum;
  }

  /// Spendable less the notes at `held`: what a send can use while other sends are on their
  /// way (Technical Paper section 9; Owner ruling C-1223 P8).
  BigInt spendableLess(Set<int> held) {
    if (held.isEmpty) return spendable;
    final at = _now.spendableAt ??= _spendableAt();
    return held.fold(spendable, (sum, position) => sum - (at[position] ?? BigInt.zero));
  }

  // The notes [spendable] counts: place in the tree -> value.
  Map<int, BigInt> _spendableAt() {
    final h = qrNewestAnchor(height + 1);
    final held = h == null ? 0 : _sizes[h]!;
    final she = qrSheAsset;
    return {
      for (final n in notes)
        if (n.spentAt == null && n.position < held && _same(n.asset, she)) n.position: n.value,
    };
  }

  /// This wallet's notes of the commitment `cm` (hex), spent ones included; none when no block
  /// read holds it.
  List<QrOwnNote> notesOf(String cm) => (_now.byCm ??= _byCm())[cm] ?? const [];

  Map<String, List<QrOwnNote>> _byCm() {
    final by = <String, List<QrOwnNote>>{};
    for (final n in notes) {
      (by[_hex(n.cm)] ??= []).add(n);
    }
    return by;
  }

  /// The places in the tree of this wallet's notes a block has spent.
  Set<int> get spentPlaces => _now.spentPlaces ??= Set.unmodifiable({
        for (final n in notes)
          if (n.spentAt != null) n.position,
      });

  /// Unspent SHE with nine confirmations that no allowed anchor holds yet (Technical Paper,
  /// "Anchors and timing"): it waits at most 7 blocks, then it is Spendable.
  BigInt get anchoring => _now.anchoring ??= _waiting(confirmed: true);

  /// Unspent SHE short of nine confirmations.
  BigInt get pending => _now.pending ??= _waiting(confirmed: false);

  /// The same SHE block by block, oldest first: the height of the block, what it holds for this
  /// wallet, and its whole confirmations so far (1 when it is the tip). Read from the chain's own
  /// blocks as [pending] is; it shows where Pending stands and moves no figure.
  List<({int height, BigInt value, int confirmations})> get pendingByBlock => _now.pendingByBlock ??= List.unmodifiable(_pendingByBlock());

  List<({int height, BigInt value, int confirmations})> _pendingByBlock() {
    final h = qrNewestAnchor(height + 1);
    final held = h == null ? 0 : _sizes[h]!;
    final she = qrSheAsset;
    final sums = <int, BigInt>{};
    for (final n in notes) {
      if (n.spentAt != null || n.position < held || !_same(n.asset, she)) continue;
      if (height - n.height + 1 >= qrAnchorMinDepth) continue;
      sums[n.height] = (sums[n.height] ?? BigInt.zero) + n.value;
    }
    final heights = sums.keys.toList()..sort();
    return [for (final at in heights) (height: at, value: sums[at]!, confirmations: height - at + 1)];
  }

  /// Every block that holds unspent SHE of this wallet the newest anchor does not hold yet
  /// (Pending and Anchoring together), oldest first: its height, what it holds, its whole
  /// confirmations (1 when it is the tip), and the blocks left until it is Spendable
  /// ([qrBlocksUntilHeld]). Read from the chain's blocks as [pending] and [anchoring] are.
  List<({int height, BigInt value, int confirmations, int blocksLeft})> get waitingByBlock => _now.waitingByBlock ??= List.unmodifiable(_waitingByBlock());

  List<({int height, BigInt value, int confirmations, int blocksLeft})> _waitingByBlock() {
    final h = qrNewestAnchor(height + 1);
    final held = h == null ? 0 : _sizes[h]!;
    final she = qrSheAsset;
    final sums = <int, BigInt>{};
    for (final n in notes) {
      // A note of no value (the change of a send that left none) waits for nothing.
      if (n.spentAt != null || n.value == BigInt.zero || n.position < held || !_same(n.asset, she)) continue;
      sums[n.height] = (sums[n.height] ?? BigInt.zero) + n.value;
    }
    final heights = sums.keys.toList()..sort();
    return [
      for (final at in heights)
        (height: at, value: sums[at]!, confirmations: height - at + 1, blocksLeft: qrBlocksUntilHeld(at, height)),
    ];
  }

  /// The unspent SHE the newest anchor does not hold, by whether it has nine confirmations.
  BigInt _waiting({required bool confirmed}) {
    final h = qrNewestAnchor(height + 1);
    final held = h == null ? 0 : _sizes[h]!;
    final she = qrSheAsset;
    var sum = BigInt.zero;
    for (final n in notes) {
      if (n.spentAt != null || n.position < held || !_same(n.asset, she)) continue;
      if ((height - n.height + 1 >= qrAnchorMinDepth) == confirmed) sum += n.value;
    }
    return sum;
  }
}

String _hex(Uint8List b) => qrHexOf(b);

bool _hex48(String s) {
  if (s.length != 96) return false;
  for (var i = 0; i < s.length; i++) {
    final c = s.codeUnitAt(i);
    final hex = (c >= 48 && c <= 57) || (c >= 97 && c <= 102);
    if (!hex) return false;
  }
  return true;
}

bool _same(Uint8List a, Uint8List b) {
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}

bool _sameList(List<int> a, List<int> b) {
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}
