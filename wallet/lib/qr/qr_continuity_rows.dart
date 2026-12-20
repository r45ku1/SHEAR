// The Block continuity card on the new chain (Owner report C-1277, 20 Dec): its rows came from
// the old chain's book, which never reads a block of the new chain, so the card said Height: 0
// beside "Checked to block 500", and Hash bonus, VAULT and Extra minted as 0 SHE.
//
// Every row here is read from the open wallet's own new-chain state (C-519: a wallet that reads
// the chain again from its seed alone shows the same figures), or it is left out:
// - Height: the last block the wallet read, the block "Checked to block N" names. A dash until
//   a node of the chain has answered in this run (the top bar's rule, W46).
// - Reserve (this wallet): what this wallet's live locks hold, from its lock book (every lock it
//   made, found with its seed in the chain's lock tree), exact to the unit. Shown at the tip
//   only, as Spendable is; a dash before. It is principal already counted in the supply, not a
//   new mint, and it is never part of Spendable.
// - Hash bonus: left out. DINS credits each share a part of the block's whole reward total, the
//   pot, the hash bonus and the levies in one figure (Technical Paper section 5, Equations 17a
//   and 18a), so no part of what this wallet was credited or claimed is the hash bonus alone;
//   and the node's wallet port serves no chain figure of it.
// - Extra minted: left out. The chain's Reserve locked return minted is the sum of every stake
//   claim's mint from genesis (Technical Paper section 6, E_rsv). The wallet keeps no such sum
//   (a wallet opened from its saved state has not read those blocks), and the wallet port serves
//   no supply figure.
import '../shear_units.dart';
import 'qr_wallet_controller.dart' show QrWalletController, QrWalletPhase;
import 'qr_wallet_ledger.dart' show QrWalletLedger;

/// One row of the card: its label, its value text (null: the row is left out, for there is no
/// live new-chain figure for it), and the key of its label.
class QrContinuityRow {
  const QrContinuityRow({required this.label, required this.value, required this.key});
  final String label;
  final String? value;
  final String key;

  @override
  String toString() => '$label: ${value ?? '(left out)'}';
}

/// The label of the row of this wallet's locks in The Reserve.
const kQrContinuityReserveLabel = 'Reserve (this wallet)';

/// The rows of the card from the new-chain ledger and the follow's phase, in order, the rows left
/// out included (value null). `ledger` null: no wallet is open yet. `nodeAnswered`: a node of the
/// chain has answered in this run (the controller's [QrWalletController.nodeTip]).
List<QrContinuityRow> qrContinuityRows(QrWalletLedger? ledger, {required QrWalletPhase? phase, bool nodeAnswered = false}) {
  // A height is the chain's at the tip, or while syncing once a node has answered: a height read
  // in an earlier run and saved is not a live one (the controller syncs on hold with no node).
  final read = ledger != null && (phase == QrWalletPhase.atTip || (phase == QrWalletPhase.syncing && nodeAnswered));
  final atTip = ledger != null && phase == QrWalletPhase.atTip;
  return [
    QrContinuityRow(label: 'Height', value: read ? '${ledger.height}' : kSheUnknown, key: 'continuum-height'),
    QrContinuityRow(label: kQrContinuityReserveLabel, value: atTip ? '${sheText(ledger.locked)} SHE' : kSheUnknown, key: 'continuum-vault'),
    const QrContinuityRow(label: 'Hash bonus', value: null, key: 'continuum-hash-bonus'),
    const QrContinuityRow(label: 'Extra minted', value: null, key: 'continuum-extra-minted'),
  ];
}

/// The rows the card shows for the open wallet's controller (null: none open yet).
List<QrContinuityRow> qrContinuityRowsOf(QrWalletController? c) => qrContinuityShown(qrContinuityRows(c?.sync.ledger, phase: c?.phase, nodeAnswered: c?.nodeTip != null));

/// The rows that have a value, in order.
List<QrContinuityRow> qrContinuityShown(List<QrContinuityRow> rows) => [
      for (final r in rows)
        if (r.value != null) r,
    ];
