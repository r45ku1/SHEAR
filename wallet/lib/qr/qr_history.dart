// Shearview History on the new chain (Owner report, 20 Dec 2026): one row for each landing of
// this wallet, built only from what the ledger read from blocks (qr_wallet_ledger.dart
// QrLanding and its notes), so a restore from the seed shows the same rows (C-519). A row is a
// transaction of a block that made or spent a note of the wallet: a mined claim, a payment in,
// a send out once it is in a block (History is landings: a send on its way is not a row), a
// lock, a Reserve action. A payment in names no sender (it is private), so its kind stands in
// for "from". Every SHE figure is whole units, and a figure the wallet does not know is a dash,
// never 0. A wallet file written before landings were kept still shows each of its notes as a
// row, with a dash for what only a landing says. Checked by test/qr_shearview_history_test.dart.
import 'dart:convert';
import 'dart:typed_data';

import '../shear_units.dart';
import 'qr_block.dart';
import 'qr_keys.dart';
import 'qr_suite.dart';
import 'qr_wallet_ledger.dart';

const kQrHistoryClaim = 'Mined claim';
const kQrHistoryReceived = 'Received';
const kQrHistorySent = 'Sent';
const kQrHistoryLocked = 'Locked';
const kQrHistoryReserve = 'Reserve';
const kQrHistoryOpening = 'Opening note';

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
  });

  /// Names the row among the wallet's rows: its block and its place there.
  final String id;
  final int height;
  final int order;

  /// What it is ([kQrHistoryClaim] and the rest), or [kSheUnknown] when the wallet file did not
  /// keep it.
  final String kind;

  /// The SHE it moved: what came in, or for a send what left for the payee. Null: not known.
  final BigInt? amount;

  /// The levy its core names, when the wallet paid it (a send, a claim, a lock, a Reserve
  /// action). Null: none paid by this wallet, or not known.
  final BigInt? fee;
  final BigInt? timeMs;
  final Uint8List? digest;
  final int? item;

  /// The memo a payment in carries: the sender's text, never a figure of the wallet's.
  final String memo;
  final List<QrOwnNote> made;
  final List<QrOwnNote> spent;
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

/// The rows of `ledger`, newest first: one pass over its landings and its notes. `timeAt` gives
/// a block's time from the headers the wallet holds, for a note no landing names.
List<QrHistoryRow> qrHistoryRows(QrWalletLedger ledger, {BigInt? Function(int height)? timeAt}) {
  final byPos = {for (final n in ledger.notes) n.position: n};
  final covered = <int>{};
  final rows = <QrHistoryRow>[];
  for (final l in ledger.landings) {
    final made = [for (final p in l.made) if (byPos[p] != null) byPos[p]!];
    final spent = [for (final p in l.spent) if (byPos[p] != null) byPos[p]!];
    covered.addAll(l.made);
    final she = made.any(_she) || spent.any(_she);
    final inSum = _sum(made), outSum = _sum(spent);
    final String kind;
    BigInt? amount;
    var paid = spent.isNotEmpty;
    if (spent.isEmpty) {
      kind = l.kind == qrKindClaim ? kQrHistoryClaim : (l.kind == qrKindReserve ? kQrHistoryReserve : kQrHistoryReceived);
      amount = she ? inSum : null;
      // A claim's levy is the wallet's own: it comes out of the wallet's credits.
      paid = l.kind == qrKindClaim;
    } else if (l.kind == qrKindReserve) {
      kind = kQrHistoryReserve;
      amount = she ? (inSum - outSum).abs() : null;
    } else {
      kind = l.kind == qrKindLock ? kQrHistoryLocked : kQrHistorySent;
      final fee = l.fee;
      final left = fee == null ? null : outSum - inSum - fee;
      amount = she && left != null && !left.isNegative ? left : null;
    }
    rows.add(QrHistoryRow._(
      id: '${l.height}.${l.item}',
      height: l.height,
      order: l.item,
      kind: kind,
      amount: amount,
      fee: paid ? l.fee : null,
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
  return rows;
}

/// The rows of a ledger, built once for each [QrWalletLedger.revision]: a frame that draws them
/// again does no work over the notes.
class QrHistoryCache {
  QrWalletLedger? _ledger;
  int _revision = -1;
  List<QrHistoryRow> _rows = const [];

  List<QrHistoryRow> rows(QrWalletLedger ledger, {BigInt? Function(int height)? timeAt}) {
    if (!identical(ledger, _ledger) || ledger.revision != _revision) {
      _rows = qrHistoryRows(ledger, timeAt: timeAt);
      _ledger = ledger;
      _revision = ledger.revision;
    }
    return _rows;
  }
}

String _date(BigInt? ms) => ms == null ? kSheUnknown : DateTime.fromMillisecondsSinceEpoch(ms.toInt(), isUtc: true).toIso8601String();

String _status(QrHistoryRow r, int tip) {
  final confs = tip - r.height + 1;
  if (r.height < 1) return 'confirmed';
  return confs >= qrAnchorMinDepth ? 'confirmed' : 'pending $confs/$qrAnchorMinDepth';
}

/// A row's first line: height, status, kind and amount, as the old chain's rows have them.
String qrHistoryTitle(QrHistoryRow r, {required int tip}) => 'h=${r.height}  ${_status(r, tip)}  ${r.kind}  ${sheTextOrUnknown(r.amount)} SHE';

/// A row's second line: the date of its block and its snippet (the memo of a payment in, else
/// the levy the wallet paid).
String qrHistorySubtitle(QrHistoryRow r) {
  final snippet = r.memo.isNotEmpty ? r.memo : (r.fee != null ? 'levy ${sheText(r.fee!)} SHE' : '');
  return '${_date(r.timeMs)}${snippet.isEmpty ? '' : '  $snippet'}';
}

/// Whether a row answers a Shearview search: its digest, kind, amount, height or memo.
bool qrHistoryMatches(QrHistoryRow r, String query) {
  final q = query.trim().toLowerCase();
  if (q.isEmpty) return true;
  final text = [
    r.digest == null ? '' : qrHexOf(r.digest!),
    r.kind,
    sheTextOrUnknown(r.amount),
    'h=${r.height}',
    '${r.height}',
    r.memo,
  ].join(' ').toLowerCase();
  return text.contains(q);
}

/// The Advanced / raw Tx detail of a row: what the block shows of that transaction and the
/// wallet's own notes in it. No sender is named: a payment in is private.
String qrHistoryRawHeader(QrHistoryRow r, {required int tip}) {
  final confs = r.height < 1 ? null : tip - r.height + 1;
  final buf = StringBuffer();
  buf.writeln('======== SHEAR TX  ${r.digest == null ? kSheUnknown : qrHexOf(r.digest!)}  ========');
  buf.writeln('kind        ${r.kind}');
  buf.writeln('status      ${_status(r, tip)}');
  buf.writeln('confs       ${confs ?? kSheUnknown}');
  buf.writeln('height      ${r.height}');
  buf.writeln('item        ${r.item ?? kSheUnknown}');
  buf.writeln('date        ${_date(r.timeMs)}');
  buf.writeln('amount      ${sheTextOrUnknown(r.amount)} SHE');
  if (r.fee != null) buf.writeln('levy        ${sheText(r.fee!)} SHE');
  for (final n in r.made) {
    buf.writeln('note in     #${n.position}  ${_she(n) ? '${sheText(n.value)} SHE' : kSheUnknown}  cm ${qrHexOf(n.cm)}');
  }
  for (final n in r.spent) {
    buf.writeln('note out    #${n.position}  ${_she(n) ? '${sheText(n.value)} SHE' : kSheUnknown}  nf ${qrHexOf(n.nf)}');
  }
  buf.writeln('========');
  return buf.toString();
}
