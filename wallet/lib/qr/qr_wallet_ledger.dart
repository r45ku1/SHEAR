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
import 'dart:typed_data';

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
import 'qr_suite.dart';
import 'qr_tree.dart';

/// The anchor rule (ledger.js): a spend in block H anchors to the tree after block h, h a
/// multiple of 8 and H - h from 9 to 73.
const int qrAnchorStep = 8;
const int qrAnchorMinDepth = 9;
const int qrAnchorMaxDepth = 73;

/// The newest anchor height a block at `height` may use, or null when there is none yet.
int? qrNewestAnchor(int height) {
  if (height < 1) throw QrError('qr_height');
  if (height < qrAnchorMinDepth) return null;
  return (height - qrAnchorMinDepth) ~/ qrAnchorStep * qrAnchorStep;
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
  QrLanding({required this.height, required this.item, required this.kind, this.mode, required this.digest, required this.fee, required this.timeMs, required this.made, required this.spent});
  final int height;
  final int item;
  final int kind;
  final int? mode;
  final Uint8List? digest;
  final BigInt? fee;
  final BigInt timeMs;
  final List<int> made;
  final List<int> spent;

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
class QrLedgerSnapshot {
  QrLedgerSnapshot._(this.height, this._tree, this._claimTree, this._notes, this._spentAt, this._sizes, this._credits, this._creditHeights, this._claimSizes, this._shares,
      this._seenClaimNullifiers,
      {int? creditCount, int? claimNullifierCount})
      : creditCount = creditCount ?? _credits!.length,
        claimNullifierCount = claimNullifierCount ?? _seenClaimNullifiers!.length;
  final int height;

  /// Whether this is the light form: the lengths of the chain-wide lists, not the lists.
  bool get light => _credits == null;

  /// How many mining credits the chain had made up to this state's block, and how many claim
  /// nullifiers it had shown.
  final int creditCount;
  final int claimNullifierCount;

  /// The same state in its light form.
  QrLedgerSnapshot lighten() => light
      ? this
      : (QrLedgerSnapshot._(height, _tree, _claimTree, _notes, _spentAt, _sizes, null, null, _claimSizes, const {}, null, creditCount: creditCount, claimNullifierCount: claimNullifierCount)
        .._frontiers = _frontiers
        .._locks = _locks?.lighten());
  final QrTreeSnapshot _tree;
  final QrTreeSnapshot _claimTree;
  final List<QrOwnNote> _notes;
  final List<int?> _spentAt;
  final Map<int, int> _sizes;

  /// The note tree's frontier at each height an anchor may name: what a spend proves under.
  Map<int, QrTreeFrontier> _frontiers = {};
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
        'notes': [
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

  /// Read back from [toJson] for the wallet of `keys`. Each note must be the one its own fields
  /// commit to, with this wallet's address and nullifier (qr_state_note), and each unspent note a
  /// path that leads to the tree's root (qr_state_tree); what is not the form is qr_state_shape.
  factory QrLedgerSnapshot.fromJson(Object? j, QrWalletKeys keys) {
    if (j is! Map) throw QrError('qr_state_shape');
    final height = j['height'];
    final rawNotes = j['notes'];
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
      for (final s in rawShares) {
        if (s is! Map) throw QrError('qr_state_shape');
        final cm = s['commitment'], nf = s['nullifier'], secret = s['secret'];
        if (cm is! String || nf is! String || !_hex48(cm) || !_hex48(nf)) throw QrError('qr_state_shape');
        // The secret is the one that makes this commitment under this wallet's claim tag, and
        // this nullifier under its claim key.
        if (secret is! String || !RegExp(r'^[0-9a-f]{64}$').hasMatch(secret)) throw QrError('qr_state_shape');
        final sec = qrHexBytes(secret, 32);
        final cks = qrClaimKeySecret(keys.sk);
        if (qrHexOf(qrShareCommit(qrClaimKeyTag(cks), sec)) != cm || qrHexOf(qrClaimNullifier(cks, sec)) != nf) throw QrError('qr_state_shape');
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
        final mode = raw['mode'];
        if (mode != null && (mode is! int || kind != qrKindReserve || mode < 1 || mode > 3)) throw QrError('qr_state_shape');
        final digest = raw['digest'] == null ? null : qrHexBytes(raw['digest'], 48);
        landings.add(QrLanding(height: h, item: item, kind: kind, mode: mode as int?, digest: digest, fee: levy, timeMs: timeMs, made: made.cast<int>(), spent: spent.cast<int>()));
      }
    }
    if (light) {
      return QrLedgerSnapshot._(height, tree, claimTree, notes, spentAt, sizes, null, null, claimSizes, const {}, null, creditCount: creditCount as int, claimNullifierCount: claimNullifierCount as int)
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
  final List<QrScanCredit> _credits = [];
  final List<int> _creditHeights = [];
  final Map<int, int> _claimSizes = {0: 0};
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

  /// Read the block at `height` (the next one) from its checked header and its scan-only body as
  /// qrWireDecode gives it. A block that does not hold is refused with its reason, and nothing
  /// changes.
  QrScanResult addBlock(int height, Uint8List header, Object? served) {
    if (height != this.height + 1) throw QrError('qr_ledger_height');
    final found = <int, (QrOpenedNote, Uint8List, int)>{};
    var spent = <Uint8List>[];
    var rhos = <Uint8List>[];
    var items = const <Object?>[];
    var parts = const <QrTxSpends>[];
    QrLockPlan? lockPlan;
    final r = qrScanBlock(header, served, tree, claimTree, lockRoot: (items) {
      lockPlan = locks.plan(height, items, keys);
      return locks.rootWith(lockPlan!);
    }, pick: (blockNotes) {
      items = ((served as Map)['body'] as Map)['items'] as List<Object?>;
      parts = qrPrunedTxSpends(items);
      spent = [for (final p in parts) ...p.spent];
      rhos = [for (final p in parts) ...p.rhos];
      if (rhos.length != blockNotes.length) throw QrError('qr_ledger_rhos');
      final slots = codes.scanSlots(height);
      for (var k = 0; k < blockNotes.length; k++) {
        for (final slot in slots) {
          final got = qrOpenNote(_deliveryKeys(slot), blockNotes[k].ct);
          if (got == null) continue;
          final counts = qrNoteCounts(blockNotes[k].cm, value: got.value, asset: got.asset, addr: qrOwnerTag(keys.nk, got.d), rho: rhos[k], r: got.r);
          if (!counts) continue;
          found[k] = (got, rhos[k], slot);
          break;
        }
      }
      return found.keys.toSet();
    });
    if (!r.ok) return r;
    locks.apply(lockPlan!);
    // The transactions that spend a note of this wallet, by their place in the block.
    final spentBy = <int, List<int>>{};
    for (var i = 0; i < parts.length; i++) {
      for (final nf in parts[i].spent) {
        final own = _byNf[_hex(nf)];
        if (own != null && own.spentAt == null) (spentBy[i] ??= []).add(own.position);
      }
    }
    for (final nf in spent) {
      _byNf[_hex(nf)]?.spentAt = height;
    }
    for (final MapEntry(key: k, value: (got, rho, slot)) in found.entries) {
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
      ));
    }
  }

  /// Read the miner's shares file (one JSON line a share). A line that is not that record, or a
  /// commitment that is not this wallet's claim tag with that secret, is refused and nothing from
  /// this text is kept. The commitment, its claim nullifier and the secret are kept in the wallet
  /// file: a claim of the share's credit is proved with the secret.
  void importMinedShares(String text) {
    final cks = qrClaimKeySecret(keys.sk);
    final tag = qrClaimKeyTag(cks);
    final parsed = qrMinedSharesFromText(text);
    final add = <String, String>{};
    final secrets = <String, String>{};
    for (final share in parsed) {
      if (!qrSameBytes(qrShareCommit(tag, share.secret), share.commitment)) throw QrError('mined_share');
      add[_hex(share.commitment)] = _hex(qrClaimNullifier(cks, share.secret));
      secrets[_hex(share.commitment)] = _hex(share.secret);
    }
    _shareByCommitment.addAll(add);
    _shareSecrets.addAll(secrets);
  }

  /// The secret of the share with this commitment, when the wallet read it from a shares file.
  Uint8List? shareSecret(Uint8List commitment) {
    final s = _shareSecrets[_hex(commitment)];
    return s == null ? null : qrHexBytes(s, 32);
  }

  /// The claim tree as the last block read left it: its size, its root, and the path of each of
  /// `positions` in it. This is what a claim proves its shares under: a claim's anchor may be the
  /// claim-tree root any of the last 73 blocks left, from the block before it on (ledger.js
  /// freshHeights), so the tip's own root is one the next block takes. The tree is made again
  /// from the credits the wallet read from the chain, each leaf in its place, and must come to
  /// the ledger's own claim tree. Null before the first block is read.
  ({int size, Uint8List root, Map<int, List<Uint8List>> paths})? claimAnchorPaths(Iterable<int> positions) {
    if (height < 1) return null;
    final size = claimTree.size;
    if (_credits.length < size) throw QrError('qr_claim_tree');
    final want = positions.toSet();
    if (want.any((p) => p < 0 || p >= size)) throw QrError('qr_tree_index');
    final at = QrNoteTree();
    for (var i = 0; i < size; i++) {
      final c = _credits[i];
      if (c.position != i) throw QrError('qr_claim_tree');
      at.append(qrClaimLeaf(c.commitment, c.amount), mark: want.contains(i));
    }
    final root = at.root();
    if (!_same(root, claimTree.root())) throw QrError('qr_claim_tree');
    return (size: size, root: root, paths: {for (final p in want) p: at.path(p)});
  }

  /// Credits this wallet holds the share secret for, in the claim tree as the last block read
  /// left it (a claim's anchor may be any of the last 73 blocks, ledger.js: a share credited in
  /// a block is claimed in the next), and that a later block has not already collected. Read by
  /// the UI: one pass over the credits, no tree work.
  BigInt get claimable {
    final held = claimTree.size;
    var sum = BigInt.zero;
    for (final c in _credits) {
      final nf = _shareByCommitment[_hex(c.commitment)];
      if (nf == null || _seenClaimNullifiers.contains(nf)) continue;
      if (c.position < held) sum += c.amount;
    }
    return sum;
  }

  /// The shares [claimable] counts, one by one, in the order the chain credited them: those in
  /// the claim tree as the last block read left it (a claim's anchor may be any of the last 73
  /// blocks, ledger.js).
  List<QrClaimableShare> get claimableShares {
    final held = claimTree.size;
    final out = <QrClaimableShare>[];
    for (var i = 0; i < _credits.length; i++) {
      final c = _credits[i];
      final nf = _shareByCommitment[_hex(c.commitment)];
      if (nf == null || _seenClaimNullifiers.contains(nf)) continue;
      if (c.position < held) out.add(QrClaimableShare(commitment: c.commitment, amount: c.amount, position: c.position, height: _creditHeights[i]));
    }
    return out;
  }

  /// The shares to claim now by the wallet's claim rule, oldest first, or null when it waits.
  List<QrClaimableShare>? claimDue() => qrClaimDue(held: claimableShares, height: height);

  /// This ledger's state now. `light`: the form to go back to from a later block of this same
  /// chain ([QrLedgerSnapshot]); it copies none of the lists that grow with the chain.
  QrLedgerSnapshot snapshot({bool light = false}) => light
      ? (QrLedgerSnapshot._(
          height,
          tree.snapshot(),
          claimTree.snapshot(),
          List.of(notes),
          [for (final n in notes) n.spentAt],
          Map.of(_sizes),
          null,
          null,
          Map.of(_claimSizes),
          const {},
          null,
          creditCount: _credits.length,
          claimNullifierCount: _seenClaimNullifiers.length,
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
          Set.of(_seenClaimNullifiers),
        )
        .._frontiers = Map.of(_frontiers)
        .._shareSecrets = Map.of(_shareSecrets)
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
    return true;
  }

  /// A whole state of an earlier block of this ledger's chain, in its light form; the state
  /// itself when it is light already, or when its lists are not the first part of this ledger's
  /// (it is then kept whole, and still restores).
  ///
  /// A wallet file an earlier wallet wrote has its claim nullifiers sorted, in the ledger and in
  /// each state. Such a state is made light only when its nullifiers are exactly the first ones
  /// of the ledger's list as it stands (they are then the smallest of every later state too,
  /// so they stay first after a whole state is restored). Any other stays whole. And a light
  /// state this wallet makes later counts every nullifier of the file, which all stand first in
  /// the list whatever their order, followed by the chain's own order. So the first
  /// `claimNullifierCount` of the list are that block's nullifiers in every case.
  QrLedgerSnapshot lightenOwn(QrLedgerSnapshot s) {
    if (s.light) return s;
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
    return light;
  }

  /// Go back to a saved state: its notes, spent where it had them spent. A whole state may be
  /// earlier or later than this one, or of another branch. A light state is an earlier block of
  /// the chain this ledger has read, and anything else is refused (qr_ledger_snapshot) with
  /// nothing changed.
  void restore(QrLedgerSnapshot s) {
    if (!holds(s)) throw QrError('qr_ledger_snapshot');
    tree.restore(s._tree);
    claimTree.restore(s._claimTree);
    if (s.light) {
      // The chain's lists up to that block are the first part of this ledger's own.
      _credits.removeRange(s.creditCount, _credits.length);
      _creditHeights.removeRange(s.creditCount, _creditHeights.length);
      final seen = _seenClaimNullifiers.take(s.claimNullifierCount).toList();
      _seenClaimNullifiers
        ..clear()
        ..addAll(seen);
    } else {
      _credits
        ..clear()
        ..addAll(s._credits!);
      _creditHeights
        ..clear()
        ..addAll(s._creditHeights!);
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
    notes
      ..clear()
      ..addAll(s._notes);
    for (var i = 0; i < notes.length; i++) {
      notes[i].spentAt = s._spentAt[i];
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

  BigInt get spendable => spendableOf(qrSheAsset);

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
  BigInt spendableLess(Set<int> held) => spendableOf(qrSheAsset, exclude: held);

  /// Unspent SHE with nine confirmations that no allowed anchor holds yet (Technical Paper,
  /// "Anchors and timing"): it waits at most 7 blocks, then it is Spendable.
  BigInt get anchoring => _waiting(confirmed: true);

  /// Unspent SHE short of nine confirmations.
  BigInt get pending => _waiting(confirmed: false);

  /// The same SHE block by block, oldest first: the height of the block, what it holds for this
  /// wallet, and its whole confirmations so far (1 when it is the tip). Read from the chain's own
  /// blocks as [pending] is; it shows where Pending stands and moves no figure.
  List<({int height, BigInt value, int confirmations})> get pendingByBlock {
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

String _hex(Uint8List b) => b.map((x) => x.toRadixString(16).padLeft(2, '0')).join();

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
