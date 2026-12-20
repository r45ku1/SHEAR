// A payment in that waits for its block (Owner order C-1275): the node's open mempool holds a
// transaction with a note for this wallet, found by trial decryption on the wallet's own side
// (qr_incoming_poll.dart), before any block holds it. It is shown at once as a line of its own
// under the Pending figure on Continuum, "Incoming: <amount> SHE · waiting for block", and as a
// waiting row "Received" in Shearview History. It is no note of the ledger and no figure: it adds
// to no sum (not Spendable, not Pending, not Anchoring, no total; C-519: every figure is the
// chain's, as a fresh restore from the seed has it), it is never a send's input, and it lives in
// memory only. When the block that holds it is read, the line goes and the note is in the chain's
// Pending figure in the same notification (never both, never neither: [qrIncomingVisible]); when
// the node no longer holds it, the line goes at the next tick. Checked by
// test/qr_incoming_waiting_test.dart.
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';

import '../she_figure.dart';
import '../shear_theme.dart';
import '../shear_units.dart';
import 'qr_block.dart';
import 'qr_history.dart' show kQrHistoryReceived, kQrHistoryWaiting;
import 'qr_keys.dart';
import 'qr_suite.dart';
import 'qr_wallet_ledger.dart';

/// The key of the line on the Continuum screen.
const Key kQrIncomingWaitingKey = Key('continuum-incoming-waiting');

/// One note for this wallet in a transaction the node's open mempool holds: wallet memory, never
/// a note of the ledger, never spendable, never selectable as a send input.
class QrIncomingWaiting {
  const QrIncomingWaiting({required this.amount, required this.asset, required this.digest, required this.cm, required this.memo, required this.seenAt});

  /// The note's value, in units of its asset.
  final BigInt amount;
  final Uint8List asset;

  /// The digest that names its transaction (qr_block.dart qrItemDigest): the id its block's
  /// landing will carry, and the node's mempool's.
  final Uint8List digest;

  /// The note's commitment: the very leaf its block will put in the tree.
  final Uint8List cm;

  /// The memo the sender wrote, as bytes (empty when none).
  final Uint8List memo;

  /// The wallet's height when it was first seen waiting.
  final int seenAt;

  bool get isShe => qrSameBytes(asset, qrSheAsset);

  /// The memo as text, as Shearview History shows a memo; empty when none.
  String get memoText {
    if (memo.isEmpty) return '';
    return utf8.decode(memo, allowMalformed: true).replaceAll('\u0000', '').trim();
  }
}

/// What of `waiting` no block read into `ledger` holds yet: a note whose commitment the ledger
/// holds, or whose transaction a landing names, has landed and is the chain's from then on. Read
/// at every build, so in the notification that reads its block the line has gone and the note is
/// in Pending.
List<QrIncomingWaiting> qrIncomingVisible(QrWalletLedger ledger, List<QrIncomingWaiting> waiting) {
  if (waiting.isEmpty) return const [];
  final held = {for (final n in ledger.notes) qrHexOf(n.cm)};
  final landed = {
    for (final l in ledger.landings)
      if (l.digest != null) qrHexOf(l.digest!),
  };
  return List.unmodifiable(waiting.where((w) => !held.contains(qrHexOf(w.cm)) && !landed.contains(qrHexOf(w.digest))));
}

/// The line for `total` SHE units waiting in `count` transactions; null when there is none, or
/// the total is not known (never a 0 painted).
String? qrIncomingWaitingText(BigInt? total, int count) {
  if (total == null || total <= BigInt.zero || count < 1) return null;
  final where = count == 1 ? kQrHistoryWaiting : '$count transactions $kQrHistoryWaiting';
  return 'Incoming: ${sheText(total)} SHE · $where';
}

/// The line for what waits: the SHE notes, their total and how many transactions hold them.
String? qrIncomingWaitingLineOf(List<QrIncomingWaiting> incoming) {
  var total = BigInt.zero;
  final txs = <String>{};
  for (final w in incoming) {
    if (!w.isShe || w.amount <= BigInt.zero) continue;
    total += w.amount;
    txs.add(qrHexOf(w.digest));
  }
  return qrIncomingWaitingText(total, txs.length);
}

/// The line directly under the Pending figure on Continuum, in the muted secondary style of the
/// Pending and Anchoring lines, the last two decimals small (SheText); nothing when none waits.
class QrIncomingWaitingLine extends StatelessWidget {
  const QrIncomingWaitingLine({super.key, required this.incoming});

  /// What waits, as [qrIncomingVisible] gives it (QrWalletController.incomingWaiting).
  final List<QrIncomingWaiting> incoming;

  @override
  Widget build(BuildContext context) {
    final line = qrIncomingWaitingLineOf(incoming);
    if (line == null) return const SizedBox.shrink();
    return SheText(line, key: kQrIncomingWaitingKey, style: TextStyle(color: shearMutedOf(context), fontSize: 13));
  }
}

/// A Shearview History row for a payment in waiting for its block: one per transaction, its kind
/// "Received" (a payment in names no sender), the SHE its notes bring, and in place of a height
/// "waiting for block".
class QrIncomingRow {
  const QrIncomingRow({required this.id, required this.seenAt, required this.amount, required this.digest, required this.memo, required this.makes});

  /// Names the row among the wallet's rows: 'in.' and the transaction's digest.
  final String id;

  /// The wallet's height when it was first seen waiting.
  final int seenAt;
  String get kind => kQrHistoryReceived;
  bool get waiting => true;

  /// The SHE its notes bring this wallet; null when they hold no SHE.
  final BigInt? amount;
  final Uint8List digest;

  /// The sender's memo, as text: drawn as foreign text, never as a figure of the wallet's.
  final String memo;

  /// Its SHE notes for this wallet: commitment and value.
  final List<({Uint8List cm, BigInt value})> makes;
}

/// The History rows of what waits ([qrIncomingVisible]), newest first: one for each transaction.
List<QrIncomingRow> incomingWaitingRows(List<QrIncomingWaiting> incoming) {
  final byTx = <String, List<QrIncomingWaiting>>{};
  for (final w in incoming) {
    (byTx[qrHexOf(w.digest)] ??= []).add(w);
  }
  final rows = [
    for (final e in byTx.entries)
      () {
        final she = e.value.where((w) => w.isShe).toList();
        final memo = e.value.map((w) => w.memoText).firstWhere((m) => m.isNotEmpty, orElse: () => '');
        return QrIncomingRow(
          id: 'in.${e.key}',
          seenAt: e.value.map((w) => w.seenAt).reduce((a, b) => a < b ? a : b),
          amount: she.isEmpty ? null : she.fold<BigInt>(BigInt.zero, (s, w) => s + w.amount),
          digest: e.value.first.digest,
          memo: memo,
          makes: [for (final w in she) (cm: w.cm, value: w.amount)],
        );
      }(),
  ];
  rows.sort((a, b) => a.seenAt != b.seenAt ? b.seenAt.compareTo(a.seenAt) : b.id.compareTo(a.id));
  return rows;
}

/// A row's first line, as Shearview History writes a waiting row's.
String qrIncomingTitle(QrIncomingRow r) => '$kQrHistoryWaiting  ${r.kind}  ${sheTextOrUnknown(r.amount)} SHE';

/// A row's second line: when it was seen, and the sender's memo.
String qrIncomingSubtitle(QrIncomingRow r) => 'seen after block ${r.seenAt}${r.memo.isEmpty ? '' : '  ${r.memo}'}';

/// Whether a row answers a Shearview search: its digest, kind, amount, "waiting for block" or memo.
bool qrIncomingMatches(QrIncomingRow r, String query) {
  final q = query.trim().toLowerCase();
  if (q.isEmpty) return true;
  return [qrHexOf(r.digest), r.kind, sheTextOrUnknown(r.amount), kQrHistoryWaiting, r.memo].join(' ').toLowerCase().contains(q);
}

/// The Advanced / raw Tx detail of a row: what the wallet read of the waiting transaction.
String qrIncomingRawHeader(QrIncomingRow r) {
  final buf = StringBuffer();
  buf.writeln('======== SHEAR TX  ${qrHexOf(r.digest)}  ========');
  buf.writeln('kind        ${r.kind}');
  buf.writeln('status      waiting');
  buf.writeln('confs       0');
  buf.writeln('height      $kQrHistoryWaiting');
  buf.writeln('seen        after block ${r.seenAt}');
  buf.writeln('amount      ${sheTextOrUnknown(r.amount)} SHE');
  for (final m in r.makes) {
    buf.writeln('note in     ${sheText(m.value)} SHE  cm ${qrHexOf(m.cm)}');
  }
  buf.writeln('========');
  return buf.toString();
}
