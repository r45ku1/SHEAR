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
const kQrSendNotAtTip = 'The wallet is still reading the chain. Send when it says CONNECTED.';
const kQrSendNoAnchor = 'Your coins are not anchored yet. Try again in a few blocks.';
const kQrSendManyNotes = 'This amount needs more than two of your coins in one send. Send a smaller amount first.';
const kQrSendNoProver = 'This build has no prover for this device.';
const kQrSendProofFailed = 'The proof could not be built on this device. Nothing was sent.';
const kQrSendNodeTakesNone = 'The node this wallet follows does not take sends yet. Nothing was sent.';
const kQrSendNodeWait = 'The node asks you to wait a few seconds. Send again then.';
const kQrSendNoAnswer = 'The node did not answer in time. Check Spendable before you send again.';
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
  switch (reason) {
    case 'qr_spend_funds':
      return kQrSendShort;
    case 'qr_send_not_at_tip':
      return kQrSendNotAtTip;
    case 'qr_spend_no_anchor':
      return kQrSendNoAnchor;
    case 'qr_spend_many_notes':
      return kQrSendManyNotes;
    case 'qr_prover_missing':
      return kQrSendNoProver;
    case 'qr_memo_len':
      return kQrSendMemoLong;
    case 'qr_send_no_node':
    case 'qr_send_refused:wallet_submit_off':
    case 'qr_wallet_closed':
    case 'qr_wallet_answer':
      return kQrSendNodeTakesNone;
    case 'qr_send_refused:wallet_submit_rate':
      return kQrSendNodeWait;
  }
  if (reason.startsWith('qr_prover_')) return kQrSendProofFailed;
  if (reason.startsWith('qr_send_refused:')) return 'The node refused this send (${reason.substring('qr_send_refused:'.length)}).';
  return 'The send could not be built ($reason). Nothing was sent.';
}

class QrSendPanel extends StatefulWidget {
  const QrSendPanel({super.key, required this.controller, required this.book, required this.prove, this.scan});

  final QrWalletController controller;

  /// The network the send is for.
  final Uint8List book;

  /// The prover: its input file in, the proof out.
  final Future<Uint8List> Function(Map<String, Object?> inputs) prove;

  /// Reads a pay code from a QR code, or null when nothing was read.
  final Future<String?> Function()? scan;

  @override
  State<QrSendPanel> createState() => _QrSendPanelState();
}

class _QrSendPanelState extends State<QrSendPanel> {
  final _to = TextEditingController();
  final _amount = TextEditingController();
  final _memo = TextEditingController();
  bool _sending = false;
  String? _line;

  @override
  void initState() {
    super.initState();
    widget.controller.addListener(_changed);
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
    if (mounted) setState(() {});
  }

  void _say(String line) {
    if (mounted) setState(() => _line = line);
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
    });
    String line;
    var sent = false;
    try {
      await widget.controller.send(
        to: to,
        amount: amount,
        fee: kQrSendLevy,
        book: widget.book,
        prove: widget.prove,
        memo: memo.isEmpty ? null : Uint8List.fromList(utf8.encode(memo)),
      );
      sent = true;
      line = kQrSendDone;
    } on QrError catch (e) {
      line = qrSendFaultLine(e.reason);
    } on TimeoutException {
      line = kQrSendNoAnswer;
    } catch (_) {
      line = qrSendFaultLine('unknown');
    }
    if (!mounted) return;
    setState(() {
      _sending = false;
      _line = line;
      if (sent) {
        _amount.clear();
        _memo.clear();
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final atTip = widget.controller.phase == QrWalletPhase.atTip;
    final line = _line ?? (atTip ? null : kQrSendNotAtTip);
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
        SheText('Levy ${sheText(kQrSendLevy)} SHE', key: const Key('flow-send-levy')),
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
      ],
    );
  }
}
