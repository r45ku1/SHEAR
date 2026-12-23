// The Send form on the new chain (order C-1141). It takes a pay code and an amount, has the
// open wallet build the send from its own notes, prove it on this device and hand it to the
// node it follows (QrWalletController.send), and says what became of it in plain words.
// Figures are whole units from the text to the chain (C-590); Spendable is not touched here:
// only the chain moves it (C-519).
import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../she_figure.dart';
import '../shear_units.dart';
import 'qr_coin_goal_line.dart';
import 'qr_coin_plan.dart' show qrPayMaxTxs;
import 'qr_hold.dart' show qrHandInKept, qrHandInRefused, qrMayHaveLanded;
import 'qr_pay_code.dart';
import 'qr_suite.dart';
import 'qr_wallet_controller.dart';

/// The levy the wallet puts on a send, in units: above the chain's floor of one unit, far under
/// its cap of a thousandth of a SHE.
final BigInt kQrSendLevy = BigInt.from(1000);

const kQrSendDone = 'Sent. The node has it. Spendable changes when the chain shows the send in a block.';
const kQrSendBadCode = 'That is not a pay code. A pay code starts with she1.';
const kQrSendBadAmount = 'Type the amount in SHE, for example 1.5. Up to eleven decimals.';
const kQrSendShort = 'Not enough Spendable for this amount plus the levy.';
const kQrSendShortLevies = 'Not enough Spendable for this amount plus the levies of the transactions it takes. Send a little less.';
const kQrSendNotAtTip = 'The wallet is still reading the chain. Send when it says CONNECTED.';
const kQrSendNoAnchor = 'Your coins are not anchored yet. Try again in a few blocks.';
const kQrSendManyNotes = 'Your coins are too small to pay this amount, even merged.';
const kQrSendMerging = 'Your coins are being merged so this payment can go. Try again when the wallet says the merging is done.';
const kQrSendMergingFirst = 'Your coins are being merged first. The wallet sends this by itself once they are.';
const kQrNoNodeReached = 'No node could be reached, so nothing was sent. Try again once the wallet is back at the tip.';
const kQrCoinsBusy = 'The wallet is still merging coins for an earlier send or lock. Try again once it is done.';
const kQrSendNoProver = 'This build has no prover for this device.';
const kQrSendProofFailed = 'The proof could not be built on this device. Nothing was sent.';
const kQrSendLinkDropped = 'The link to the node dropped before it answered. It may still land: check History and Spendable before you send again.';
const kQrSendFileFault = 'The wallet file could not be written, so nothing was started. Nothing was sent.';
const kQrSendKept = 'No node has said yes to this send. The wallet keeps it and looks after it by itself, also after it was closed: the line below says how it stands. Do not send it again.';
const kQrSendRefused = 'A node refused this send. What was handed in has left this wallet all the same and may still land, so its coins are held: the line below says until when. Do not send it again before then.';
const kQrSendNodeTakesNone = 'The node this wallet follows does not take sends yet. Nothing was sent.';
const kQrSendNoAnswer = 'The node did not answer in time. It may still land: check History and Spendable before you send again.';
const kQrSendMemoLong = 'The memo is too long.';
const kQrSendProving = 'Building the proof on this device. This takes a few seconds.';

/// SHE text as whole units: digits, and at most eleven decimals. Null for anything else, and
/// for zero.
BigInt? qrParseShe(String text) {
  final m = RegExp(r'^(\d{1,9})(?:\.(\d{1,' '$kSheDecimals' r'}))?$').firstMatch(text.trim());
  if (m == null) return null;
  final units = BigInt.parse(m.group(1)!) * BigInt.from(10).pow(kSheDecimals) + BigInt.parse((m.group(2) ?? '').padRight(kSheDecimals, '0'));
  return units == BigInt.zero ? null : units;
}

/// The line the form shows for a refusal (a QrError reason).
String qrSendFaultLine(String reason) {
  // What became of a send the wallet made by itself, or of the merging for it: the goal's own
  // words, which never say nothing was sent of a send that may have gone.
  if (qrIsCoinFault(reason)) return qrCoinFaultLine(reason);
  switch (reason) {
    case 'qr_send_unreached':
      return kQrNoNodeReached;
    case 'qr_spend_funds':
      return kQrSendShort;
    case 'qr_spend_levies':
      return kQrSendShortLevies;
    case 'qr_send_not_at_tip':
      return kQrSendNotAtTip;
    case 'qr_spend_no_anchor':
      return kQrSendNoAnchor;
    case 'qr_spend_many_notes':
      return kQrSendManyNotes;
    case 'qr_spend_merging':
      return kQrSendMerging;
    case 'qr_coins_busy':
      return kQrCoinsBusy;
    case 'qr_prover_missing':
      return kQrSendNoProver;
    case 'qr_memo_len':
      return kQrSendMemoLong;
    case 'qr_send_no_node':
      return kQrSendNodeTakesNone;
    // The link dropped under the hand-in: the node may hold it.
    case 'qr_wallet_closed':
    case 'qr_wallet_answer':
      return kQrSendLinkDropped;
    case 'qr_wallet_file':
      return kQrSendFileFault;
    case qrHandInKept:
      return kQrSendKept;
    case qrHandInRefused:
      return kQrSendRefused;
  }
  if (reason.startsWith('qr_prover_')) return kQrSendProofFailed;
  if (reason.startsWith('qr_pay_partial:')) {
    final parts = reason.split(':');
    final sent = BigInt.tryParse(parts.length > 1 ? parts[1] : '');
    final why = parts.length > 2 ? parts.sublist(2).join(':') : 'unknown';
    if (sent != null) return qrPayPartialLine(sent, why);
  }
  // Handed in, and no answer: never that nothing was sent.
  if (qrMayHaveLanded(QrError(reason))) return kQrSendNoAnswer;
  return 'The send could not be built ($reason). Nothing was sent.';
}

/// A split send the node took only part of. The part it did not answer, or refused, may still land, and that
/// is said: the send stops there.
String qrPayPartialLine(BigInt sent, String why) => qrMayHaveLanded(QrError(why))
    ? 'Only ${sheText(sent)} SHE of it surely went to the node. ${qrPartUnanswered(why)} Check History and Spendable before you send the rest.'
    : 'Only ${sheText(sent)} SHE of it went to the node. The rest was not sent (${qrHandInWhy(why)}). Check History and Spendable before you send the rest.';

/// The Send form's line for a send paid in `txs` transactions with levy `fee` each.
String qrSendDoneLine(int txs, BigInt fee) => txs <= 1
    ? kQrSendDone
    : 'Sent in $txs transactions, all for the next block: levies ${sheText(fee * BigInt.from(txs))} SHE in all. The node has them. Spendable changes when the chain shows them in a block.';

/// The levy the form shows for a send of `txs` transactions. A send the coins cannot pay
/// without merging first (`txs` null) pays a levy for each merge and each transaction after:
/// `merges` says how many merges, when the plan knows.
String qrSendLevyLine(int? txs, BigInt fee, {int? merges}) {
  if (txs == null) {
    final first = merges == null || merges <= 0 ? 'your coins are merged first' : (merges == 1 ? '1 merge first' : '$merges merges first');
    return 'Levy ${sheText(fee)} SHE a transaction: $first, then up to $qrPayMaxTxs transactions';
  }
  return txs <= 1 ? 'Levy ${sheText(fee)} SHE' : 'Levy ${sheText(fee * BigInt.from(txs))} SHE: $txs transactions of ${sheText(fee)} SHE each';
}

class QrSendPanel extends StatefulWidget {
  const QrSendPanel({super.key, required this.controller, required this.book, required this.prove, this.scan, this.phone = false});

  final QrWalletController controller;

  /// The network the send is for.
  final Uint8List book;

  /// The prover: its input file in, the proof out.
  final Future<Uint8List> Function(Map<String, Object?> inputs) prove;

  /// Reads a pay code from a QR code, or null when nothing was read.
  final Future<String?> Function()? scan;

  /// As [QrCoinGoalLine.phone].
  final bool phone;

  @override
  State<QrSendPanel> createState() => _QrSendPanelState();
}

class _QrSendPanelState extends State<QrSendPanel> {
  final _to = TextEditingController();
  final _amount = TextEditingController();
  final _memo = TextEditingController();
  bool _sending = false;
  String? _line;

  // The transactions [_line] speaks of, when it speaks of any.
  QrLineTxs? _lineTxs;

  // The merging [_line] speaks of, when it does: the one this form started, or the one it met.
  QrCoinGoal? _lineGoal;

  @override
  void initState() {
    super.initState();
    widget.controller.addListener(_changed);
    _amount.addListener(_changed);
  }

  @override
  void didUpdateWidget(QrSendPanel old) {
    super.didUpdateWidget(old);
    if (old.controller != widget.controller) {
      old.controller.removeListener(_changed);
      widget.controller.addListener(_changed);
    }
  }

  @override
  void dispose() {
    widget.controller.removeListener(_changed);
    _to.dispose();
    _amount.dispose();
    _memo.dispose();
    super.dispose();
  }

  void _changed() {
    if (!mounted) return;
    setState(() {
      if (_lineOver) _line = null;
    });
  }

  // "The wallet sends this by itself" stands only while it merges for it, and "still merging" only
  // while that goal and its own send are not over: the goal line then says what became of them. Such a
  // line is forgotten once it is over, so a later merging for something else does not bring it back.
  // That the node has a send stands until it is known not to have gone, and that one may still land
  // until that is settled: the hold line or History then says what became of it.
  bool get _lineOver {
    final c = widget.controller;
    if (_lineTxs?.over(c) ?? false) return true;
    if (_line != kQrSendMergingFirst && _line != kQrCoinsBusy) return false;
    final g = c.coinGoal;
    if (g != null && identical(g, _lineGoal)) return false;
    return _line == kQrSendMergingFirst || c.coinEnding == null;
  }

  // What the amount typed costs in levies now: the transactions it takes, or, when the coins
  // cannot pay it without merging first, the merges that come before them.
  String _levyLine() {
    final amount = qrParseShe(_amount.text);
    final c = widget.controller;
    if (amount == null || c.phase != QrWalletPhase.atTip) return qrSendLevyLine(1, kQrSendLevy);
    final txs = c.payTxs(amount, kQrSendLevy);
    // More than Spendable holds: the tap says so; no plan of merges to show.
    final spendable = c.spendable;
    if (txs == null && spendable != null && amount + kQrSendLevy > spendable) return qrSendLevyLine(1, kQrSendLevy);
    if (txs != null) return qrSendLevyLine(txs, kQrSendLevy);
    // No plan of merges pays it (the coins do not cover the levies of the transactions it
    // takes, or are too small even merged): the tap says so, and no merging is promised.
    final merges = c.payMerges(amount, kQrSendLevy);
    return merges == null ? qrSendLevyLine(1, kQrSendLevy) : qrSendLevyLine(null, kQrSendLevy, merges: merges);
  }

  void _say(String line) {
    if (!mounted) return;
    setState(() {
      _line = line;
      _lineTxs = null;
    });
  }

  static String _code(String raw) {
    var s = raw.trim();
    if (s.startsWith('shear:')) s = s.substring(6).trim();
    return s;
  }

  Future<void> _send() async {
    if (_sending) return;
    final QrPayCode to;
    try {
      to = qrDecodePayCode(_code(_to.text));
    } catch (_) {
      return _say(kQrSendBadCode);
    }
    final amount = qrParseShe(_amount.text);
    if (amount == null) return _say(kQrSendBadAmount);
    final memo = _memo.text.trim();
    final spendable = widget.controller.spendable;
    if (spendable != null && amount + kQrSendLevy > spendable) return _say(kQrSendShort);
    setState(() {
      _sending = true;
      _line = kQrSendProving;
      _lineTxs = null;
    });
    String line;
    var sent = false;
    final txs = QrLineTxs(widget.controller, const {'send'});
    try {
      // Two coins, or up to four transactions in the next block; else the wallet merges coins
      // first and sends it by itself (qr_coin_plan.dart).
      final paid = await widget.controller.pay(
        to: to,
        amount: amount,
        fee: kQrSendLevy,
        book: widget.book,
        prove: widget.prove,
        memo: memo.isEmpty ? null : Uint8List.fromList(utf8.encode(memo)),
      );
      sent = true;
      line = paid.merging ? kQrSendMergingFirst : qrSendDoneLine(paid.sent.length, kQrSendLevy);
    } on QrError catch (e) {
      // Its first merging step got no answer: the wallet still merges for it and sends it by itself,
      // so the form lets it go as any send that is merging. The goal line says the rest.
      sent = e.reason == qrMergeUnanswered;
      line = sent ? kQrSendMergingFirst : qrSendFaultLine(e.reason);
    } catch (e) {
      line = qrMayHaveLanded(e) ? kQrSendNoAnswer : qrSendFaultLine('unknown');
    }
    if (!mounted) return;
    // A send that went, or may still land, leaves no filled form: its coins are held, so a second press
    // would pay the same again from other coins. Of one that stopped at a part, the form keeps what was
    // surely not sent, and says so.
    txs.done(widget.controller);
    final rest = txs.unsent(widget.controller);
    if (rest != null) line = '$line The amount in the form was set to the ${sheText(rest)} SHE that was not sent.';
    setState(() {
      _sending = false;
      _line = line;
      _lineTxs = txs;
      _lineGoal = widget.controller.coinGoal;
      if (sent || txs.held || rest != null) {
        _amount.text = rest == null ? '' : sheText(rest);
        _memo.clear();
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final atTip = widget.controller.phase == QrWalletPhase.atTip;
    final said = _lineOver ? null : _line;
    final line = said ?? (atTip ? null : kQrSendNotAtTip);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const SheText('Send', style: TextStyle(fontWeight: FontWeight.w700)),
        const SizedBox(height: 8),
        TextField(
          key: const Key('flow-to'),
          controller: _to,
          maxLines: 3,
          minLines: 1,
          autocorrect: false,
          enableSuggestions: false,
          style: const TextStyle(fontFamily: 'monospace', fontSize: 12),
          decoration: const InputDecoration(labelText: 'To (a she1 pay code)'),
        ),
        const SizedBox(height: 8),
        Row(
          children: [
            Expanded(
              child: OutlinedButton(
                key: const Key('flow-paste'),
                onPressed: _sending
                    ? null
                    : () async {
                        final data = await Clipboard.getData(Clipboard.kTextPlain);
                        final text = data?.text;
                        if (text != null && text.trim().isNotEmpty && mounted) setState(() => _to.text = _code(text));
                      },
                child: const SheText('Paste'),
              ),
            ),
            if (widget.scan != null) ...[
              const SizedBox(width: 8),
              Expanded(
                child: OutlinedButton(
                  key: const Key('scan-qr'),
                  onPressed: _sending
                      ? null
                      : () async {
                          final text = await widget.scan!();
                          if (text != null && text.trim().isNotEmpty && mounted) setState(() => _to.text = _code(text));
                        },
                  child: const SheText('Scan QR code'),
                ),
              ),
            ],
          ],
        ),
        const SizedBox(height: 12),
        TextField(
          key: const Key('flow-amount'),
          controller: _amount,
          keyboardType: const TextInputType.numberWithOptions(decimal: true),
          decoration: const InputDecoration(labelText: 'Amount SHE'),
        ),
        const SizedBox(height: 8),
        TextField(
          key: const Key('flow-memo'),
          controller: _memo,
          decoration: const InputDecoration(labelText: 'Memo (optional, only the receiver reads it)'),
        ),
        const SizedBox(height: 8),
        SheText(_levyLine(), key: const Key('flow-send-levy')),
        const SizedBox(height: 8),
        FilledButton(
          key: const Key('flow-send'),
          onPressed: _sending || !atTip ? null : () => unawaited(_send()),
          child: SheText(_sending ? 'Sending' : 'Send'),
        ),
        if (line != null) ...[
          const SizedBox(height: 8),
          SheText(line, key: const Key('flow-send-result')),
        ],
        QrCoinGoalLine(controller: widget.controller, phone: widget.phone),
      ],
    );
  }
}
