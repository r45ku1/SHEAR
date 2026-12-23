// Which of the wallet's own coins a send spends, worked out from the opening of the note it pays, and what
// the blocks the wallet has read say of those coins. For a send whose transaction the wallet file does
// not name: rho of a send's first note is made from the nullifiers of its two inputs (qr_keys.dart
// qrOutputRho), and a send of one coin makes the second from the first (qr_spend.dart qrDummyNullifier), so
// the coins are found with no node asked.
import 'dart:typed_data';

import 'qr_block.dart' show qrSameBytes;
import 'qr_keys.dart' show qrNoteCommit, qrOutputRho, qrSheAsset;
import 'qr_spend.dart' show qrDummyNullifier;
import 'qr_wallet_ledger.dart' show QrLanding, QrOwnNote, QrWalletLedger;

/// What the wallet's own blocks say of a send, by the coins it spends.
enum QrOpeningFate {
  /// No block read spends any of them.
  unspent,

  /// A block has a send of the same coins that pays the same amount: this one, or another in its place. Once
  /// that block stands no other send of them can land.
  landed,

  /// A block has another transaction that spends one of them.
  other,
}

/// The search for the coins of the send whose first note has `rho`, among those `ledger` holds now, spent ones
/// too. It goes on a part at a time ([look]): every pair of coins may have to be tried.
class QrOpeningCoins {
  QrOpeningCoins(this.ledger, this.rho) : _coins = [for (final n in ledger.notes) if (qrSameBytes(n.asset, qrSheAsset)) n.nf];
  final QrWalletLedger ledger;
  final Uint8List rho;
  final List<Uint8List> _coins;
  int _i = 0, _j = 0;

  /// The nullifiers of the coins; null while they are not found.
  List<Uint8List>? found;

  /// All were tried, and the ledger holds other coins since.
  bool get stale => found == null && _i >= _coins.length && ledger.notes.where((n) => qrSameBytes(n.asset, qrSheAsset)).length != _coins.length;

  /// Tries up to `most` more coins and pairs.
  void look(int most) {
    for (var left = most; left > 0 && found == null && _i < _coins.length; left--) {
      final a = _coins[_i];
      if (_j == _i) {
        if (_makes(a, qrDummyNullifier(ledger.keys.sk, a))) found = [a];
        _i++;
        _j = 0;
      } else {
        final b = _coins[_j++];
        if (_makes(a, b) || _makes(b, a)) found = [a, b];
      }
    }
  }

  bool _makes(Uint8List nf0, Uint8List nf1) => qrSameBytes(qrOutputRho(nf0, nf1, 0), rho);

  /// What the blocks read say of a send of `value` rho with these coins. Null when they are not found (yet),
  /// or the ledger does not hold one of them.
  QrOpeningFate? fate(BigInt value) => _look(value)?.fate;

  /// Whether a block has the very payment of `value` rho, with the blind `r`, to the address `addr`: the note this
  /// opening makes for that address is the one the send of these coins pays, by the block. False when the
  /// wallet does not have that note: it is kept with each send read ([QrLanding.pays]); of one read
  /// before it was kept, it may be the leaf beside the change, and that one is known while the tree has its path.
  bool paid(BigInt value, Uint8List r, Uint8List addr) {
    final l = _look(value)?.by;
    if (l == null) return false;
    var cm = l.pays;
    if (cm == null) {
      for (final at in l.made) {
        if (ledger.tree.marked.contains(at)) cm = ledger.tree.path(at).first;
      }
    }
    return cm != null && qrSameBytes(cm, qrNoteCommit(value: value, asset: qrSheAsset, addr: addr, rho: rho, r: r));
  }

  // The same, with the landing of that send when one is known.
  ({QrOpeningFate fate, QrLanding? by})? _look(BigInt value) {
    final nfs = found;
    if (nfs == null) return null;
    final own = <QrOwnNote>[for (final n in ledger.notes) if (nfs.any((nf) => qrSameBytes(nf, n.nf))) n];
    if (own.length != nfs.length) return null;
    if (own.every((n) => n.spentAt == null)) return (fate: QrOpeningFate.unspent, by: null);
    final places = {for (final n in own) n.position};
    for (final l in ledger.landings) {
      if (!l.spent.any(places.contains)) continue;
      if (l.spent.length != places.length || !l.spent.every(places.contains)) return (fate: QrOpeningFate.other, by: null);
      final fee = l.fee;
      if (fee == null) break;
      var paid = -fee;
      for (final n in ledger.notes) {
        if (places.contains(n.position)) paid += n.value;
        if (l.made.contains(n.position)) paid -= n.value;
      }
      return paid == value ? (fate: QrOpeningFate.landed, by: l) : (fate: QrOpeningFate.other, by: null);
    }
    // Spent, and by what is not known: it may have been this one.
    return (fate: QrOpeningFate.landed, by: null);
  }
}
