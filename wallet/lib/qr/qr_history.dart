// Shearview History on the new chain (Owner report, 20 Dec 2026; addendum C-1269): one row for
// each landing of this wallet, built only from what the ledger read from blocks (qr_wallet_ledger
// .dart QrLanding and its notes), so a restore from the seed shows the same rows (C-519). A row is
// a transaction of a block that made or spent a note of the wallet: a mined claim, a payment in,
// a send out, a Vortex lock (a lock transaction), a stake claim and a lock withdrawal (Reserve
// actions of mode claim and withdraw), a vote. A payment in names no sender (it is private), so
// its kind stands in for "from". Every SHE figure is whole units, and a figure the wallet does not
// know is a dash, never 0. A wallet file written before landings were kept still shows each of
// its notes as a row, with a dash for what only a landing says.
//
// A transaction the wallet handed in and a node took is a row at once, waiting for its block
// (QrWalletController.waitingTxs, [QrHandedTx]: wallet memory, gone when the app is closed, until
// its block). Once its block is
// read the landed row takes its place in the same build: a waiting row is left out as soon as a
// landing carries its digest or a block has spent a note it spends.
// Checked by test/qr_shearview_history_test.dart, qr_shearview_history_reserve_test.dart and
// qr_shearview_history_waiting_test.dart.
import 'dart:convert';
import 'dart:typed_data';

import '../shear_units.dart';
import 'qr_block.dart';
import 'qr_keys.dart';
import 'qr_suite.dart';
import 'qr_wallet_controller.dart';
import 'qr_wallet_ledger.dart';

const kQrHistoryClaim = 'Mined claim';
const kQrHistoryReceived = 'Received';
const kQrHistorySent = 'Sent';
const kQrHistoryLock = 'Vortex lock';
const kQrHistoryStakeClaim = 'Stake claim';
const kQrHistoryWithdraw = 'Lock withdrawal';
const kQrHistoryVote = 'Vote';
const kQrHistoryReserve = 'Reserve';
const kQrHistoryOpening = 'Opening note';

/// Shown in place of the height of a row whose block has not come.
const kQrHistoryWaiting = 'waiting for block';

// The Reserve modes as a Reserve core names them (reserve_tx.js).
const int _withdraw = 1, _claim = 2, _vote = 3;

/// A note a waiting transaction makes, as its raw Tx detail lists it: its commitment, and its
/// value when the wallet knows it.
typedef QrWaitingNote = ({Uint8List cm, BigInt? value});

/// The chain's item kind and Reserve mode of a transaction the wallet handed in
/// ([QrHandedTx.kind]: 'send', 'lock', or a Reserve action's mode).
(int, int?) _handedKind(String kind) => switch (kind) {
      'send' => (qrKindSpend, null),
      'lock' => (qrKindLock, null),
      'withdraw' => (qrKindReserve, _withdraw),
      'claim' => (qrKindReserve, _claim),
      'vote' => (qrKindReserve, _vote),
      _ => (-1, null),
    };

/// What the row of a transaction handed in shows it moved, by the rule of its landed row: a send
/// what goes to the payee, a lock what it locks, a stake claim the return minted, a withdrawal
/// the lock's unit, a vote its levy.
BigInt _handedAmount(QrHandedTx t) => switch (t.kind) {
      'claim' || 'withdraw' => t.mint,
      'vote' => t.fee,
      _ => t.amount,
    };

/// The value of the wallet's own note a transaction handed in makes: a send's or a lock's
/// change, a vote's coin less its levy, a stake claim's or a withdrawal's mint less its levy.
BigInt _handedNote(QrHandedTx t) => switch (t.kind) {
      'claim' || 'withdraw' => t.mint - t.fee,
      _ => t.change,
    };

class QrHistoryRow {
  QrHistoryRow._({
    required this.id,
    required this.height,
    required this.order,
    required this.kind,
    required this.amount,
    required this.fee,
    required this.timeMs,
    required this.digest,
    required this.item,
    required this.memo,
    required this.made,
    required this.spent,
    this.waiting = false,
    this.makes = const [],
    this.lock,
  });

  /// Names the row among the wallet's rows: its block and its place there, or for a waiting row
  /// its digest.
  final String id;

  /// Its block; for a waiting row the wallet's height when it was handed in.
  final int height;
  final int order;

  /// What it is ([kQrHistoryClaim] and the rest), or [kSheUnknown] when the wallet file did not
  /// keep it.
  final String kind;

  /// The SHE it moved, by its kind's rule: a send what goes to the payee, a claim its note, a
  /// lock what it locks, a stake claim the return minted, a withdrawal the lock's unit, a vote
  /// its levy. Null: not known.
  final BigInt? amount;

  /// The levy its core names, when the wallet paid it. Null: none paid by this wallet, or not
  /// known.
  final BigInt? fee;
  final BigInt? timeMs;
  final Uint8List? digest;
  final int? item;

  /// The memo a payment in carries: the sender's text, never a figure of the wallet's.
  final String memo;
  final List<QrOwnNote> made;
  final List<QrOwnNote> spent;

  /// Handed in, its block not read yet.
  final bool waiting;

  /// The notes a waiting row's transaction makes, and the lock leaf it spends.
  final List<QrWaitingNote> makes;
  final int? lock;
}

bool _she(QrOwnNote n) => qrSameBytes(n.asset, qrSheAsset);

BigInt _sum(Iterable<QrOwnNote> notes) => notes.where(_she).fold(BigInt.zero, (s, n) => s + n.value);

String _memoOf(Iterable<QrOwnNote> notes) {
  for (final n in notes) {
    if (n.memo.isEmpty) continue;
    final text = utf8.decode(n.memo, allowMalformed: true).replaceAll('\u0000', '').trim();
    if (text.isNotEmpty) return text;
  }
  return '';
}

String _kindOf(int kind, int? mode, {required bool spends}) {
  switch (kind) {
    case qrKindClaim:
      return kQrHistoryClaim;
    case qrKindLock:
      return kQrHistoryLock;
    case qrKindReserve:
      return switch (mode) { _withdraw => kQrHistoryWithdraw, _claim => kQrHistoryStakeClaim, _vote => kQrHistoryVote, _ => kQrHistoryReserve };
    default:
      return spends ? kQrHistorySent : kQrHistoryReceived;
  }
}

/// The rows of `ledger`, newest first: one pass over its landings, its notes and `waiting` (what
/// the wallet handed in; a row of its own at the top until its block is read).
List<QrHistoryRow> qrHistoryRows(QrWalletLedger ledger, {BigInt? Function(int height)? timeAt, List<QrHandedTx> waiting = const []}) {
  final byPos = {for (final n in ledger.notes) n.position: n};
  final covered = <int>{};
  final landed = <String>{};
  final rows = <QrHistoryRow>[];
  for (final l in ledger.landings) {
    final made = [for (final p in l.made) if (byPos[p] != null) byPos[p]!];
    final spent = [for (final p in l.spent) if (byPos[p] != null) byPos[p]!];
    covered.addAll(l.made);
    if (l.digest != null) landed.add(qrHexOf(l.digest!));
    final she = made.any(_she) || spent.any(_she);
    final inSum = _sum(made), outSum = _sum(spent);
    final fee = l.fee;
    final kind = _kindOf(l.kind, l.mode, spends: spent.isNotEmpty);
    BigInt? amount;
    // Whether the levy is the wallet's: it spent into the transaction, or the levy comes out of
    // what the transaction gives the wallet (a claim, a Reserve action).
    var paid = true;
    switch (kind) {
      case kQrHistoryReceived:
        amount = inSum;
        paid = false;
      case kQrHistoryClaim:
        amount = inSum;
      case kQrHistorySent || kQrHistoryLock:
        // What left the wallet past its own change and the levy: to the payee, or into the locks.
        final left = fee == null ? null : outSum - inSum - fee;
        amount = left != null && !left.isNegative ? left : null;
      case kQrHistoryStakeClaim || kQrHistoryWithdraw:
        // What the chain minted into the wallet's note: the locked return, or the lock's unit.
        final mint = fee == null ? null : inSum - outSum + fee;
        amount = mint != null && !mint.isNegative ? mint : null;
      case kQrHistoryVote:
        amount = fee;
      default:
        amount = (inSum - outSum).abs();
    }
    if (!she) amount = null;
    rows.add(QrHistoryRow._(
      id: '${l.height}.${l.item}',
      height: l.height,
      order: l.item,
      kind: kind,
      amount: amount,
      fee: paid ? fee : null,
      timeMs: l.timeMs,
      digest: l.digest,
      item: l.item,
      memo: _memoOf(made),
      made: made,
      spent: spent,
    ));
  }
  for (final n in ledger.notes) {
    if (covered.contains(n.position)) continue;
    rows.add(QrHistoryRow._(
      id: '${n.height}.n${n.position}',
      height: n.height,
      order: -1,
      kind: n.height == 0 ? kQrHistoryOpening : kSheUnknown,
      amount: _she(n) ? n.value : null,
      fee: null,
      timeMs: timeAt?.call(n.height),
      digest: null,
      item: null,
      memo: _memoOf([n]),
      made: [n],
      spent: const [],
    ));
  }
  rows.sort((a, b) => a.height != b.height ? b.height.compareTo(a.height) : (a.order != b.order ? b.order.compareTo(a.order) : b.id.compareTo(a.id)));
  // What waits, on top, newest hand-in first: left out once its block is read (a landing with
  // its digest) or a block has spent a note it spends (it can never land then).
  final open = <QrHistoryRow>[];
  for (final w in waiting) {
    // Only what a node took: a transaction still being proved is no row.
    if (w.state != QrHandedState.waiting) continue;
    final id = qrHexOf(w.digest);
    if (landed.contains(id)) continue;
    if (w.spent.any((p) => byPos[p]?.spentAt != null)) continue;
    final (kind, mode) = _handedKind(w.kind);
    open.add(QrHistoryRow._(
      id: 'w.$id',
      height: w.handedAt,
      order: 0,
      kind: kind < 0 ? kSheUnknown : _kindOf(kind, mode, spends: true),
      amount: _handedAmount(w),
      fee: w.fee,
      timeMs: null,
      digest: w.digest,
      item: null,
      memo: '',
      made: const [],
      spent: [for (final p in w.spent) if (byPos[p] != null) byPos[p]!],
      waiting: true,
      makes: [for (final cm in w.notes) (cm: cm, value: _handedNote(w))],
      lock: w.lock,
    ));
  }
  open.sort((a, b) => b.height.compareTo(a.height));
  return [...open, ...rows];
}

/// The rows of a ledger, built once for each [QrWalletLedger.revision] and waiting list: a frame
/// that draws them again does no work over the notes.
class QrHistoryCache {
  QrWalletLedger? _ledger;
  int _revision = -1;
  String _waiting = '';
  List<QrHistoryRow> _rows = const [];

  List<QrHistoryRow> rows(QrWalletLedger ledger, {BigInt? Function(int height)? timeAt, List<QrHandedTx> waiting = const []}) {
    final key = [for (final w in waiting) '${qrHexOf(w.digest)}@${w.handedAt}.${w.state.index}'].join(',');
    if (!identical(ledger, _ledger) || ledger.revision != _revision || key != _waiting) {
      _rows = qrHistoryRows(ledger, timeAt: timeAt, waiting: waiting);
      _ledger = ledger;
      _revision = ledger.revision;
      _waiting = key;
    }
    return _rows;
  }
}

String _date(BigInt? ms) => ms == null ? kSheUnknown : DateTime.fromMillisecondsSinceEpoch(ms.toInt(), isUtc: true).toIso8601String();

String _status(QrHistoryRow r, int tip) {
  if (r.waiting) return 'waiting';
  final confs = tip - r.height + 1;
  if (r.height < 1) return 'confirmed';
  return confs >= qrAnchorMinDepth ? 'confirmed' : 'pending $confs/$qrAnchorMinDepth';
}

/// A row's first line: height, status, kind and amount, as the old chain's rows have them; a
/// waiting row says so in place of its height.
String qrHistoryTitle(QrHistoryRow r, {required int tip}) => r.waiting
    ? '$kQrHistoryWaiting  ${r.kind}  ${sheTextOrUnknown(r.amount)} SHE'
    : 'h=${r.height}  ${_status(r, tip)}  ${r.kind}  ${sheTextOrUnknown(r.amount)} SHE';

/// A row's second line: the date of its block (for a waiting row, the block it was handed in
/// after) and its snippet (the memo of a payment in, else the levy the wallet paid).
String qrHistorySubtitle(QrHistoryRow r) {
  final snippet = r.memo.isNotEmpty ? r.memo : (r.fee != null ? 'levy ${sheText(r.fee!)} SHE' : '');
  final when = r.waiting ? 'handed in after block ${r.height}' : _date(r.timeMs);
  return '$when${snippet.isEmpty ? '' : '  $snippet'}';
}

/// Whether a row answers a Shearview search: its digest, kind, amount, height or memo.
bool qrHistoryMatches(QrHistoryRow r, String query) {
  final q = query.trim().toLowerCase();
  if (q.isEmpty) return true;
  final text = [
    r.digest == null ? '' : qrHexOf(r.digest!),
    r.kind,
    sheTextOrUnknown(r.amount),
    if (!r.waiting) 'h=${r.height}',
    if (!r.waiting) '${r.height}',
    if (r.waiting) kQrHistoryWaiting,
    r.memo,
  ].join(' ').toLowerCase();
  return text.contains(q);
}

/// The Advanced / raw Tx detail of a row: what the block shows of that transaction and the
/// wallet's own notes in it, or for a waiting row what the wallet handed in. No sender is named:
/// a payment in is private.
String qrHistoryRawHeader(QrHistoryRow r, {required int tip}) {
  final confs = r.waiting ? 0 : (r.height < 1 ? null : tip - r.height + 1);
  final buf = StringBuffer();
  buf.writeln('======== SHEAR TX  ${r.digest == null ? kSheUnknown : qrHexOf(r.digest!)}  ========');
  buf.writeln('kind        ${r.kind}');
  buf.writeln('status      ${_status(r, tip)}');
  buf.writeln('confs       ${confs ?? kSheUnknown}');
  if (r.waiting) {
    buf.writeln('height      $kQrHistoryWaiting');
    buf.writeln('handed in   after block ${r.height}');
  } else {
    buf.writeln('height      ${r.height}');
    buf.writeln('item        ${r.item ?? kSheUnknown}');
    buf.writeln('date        ${_date(r.timeMs)}');
  }
  buf.writeln('amount      ${sheTextOrUnknown(r.amount)} SHE');
  if (r.fee != null) buf.writeln('levy        ${sheText(r.fee!)} SHE');
  for (final n in r.made) {
    buf.writeln('note in     #${n.position}  ${_she(n) ? '${sheText(n.value)} SHE' : kSheUnknown}  cm ${qrHexOf(n.cm)}');
  }
  for (final m in r.makes) {
    buf.writeln('note in     ${m.value == null ? kSheUnknown : '${sheText(m.value!)} SHE'}  cm ${qrHexOf(m.cm)}');
  }
  for (final n in r.spent) {
    buf.writeln('note out    #${n.position}  ${_she(n) ? '${sheText(n.value)} SHE' : kSheUnknown}  nf ${qrHexOf(n.nf)}');
  }
  if (r.lock != null) buf.writeln('lock out    #${r.lock}');
  buf.writeln('========');
  return buf.toString();
}
