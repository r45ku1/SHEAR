// The Claim control under Flux on the new chain (order C-1141). It is always shown. A tap has the
// open wallet build a claim of its credited shares, prove it on this device and hand it to the
// node it follows (QrWalletController.claim), and the line under it says what became of it in
// plain words. Claimable is not touched here: only the chain moves it (C-519).
import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';

import 'qr_send_panel.dart' show kQrSendLevy;
import 'qr_suite.dart';
import 'qr_wallet_controller.dart';

const kQrClaimNotKnown = 'Claimable is not known until the wallet is at the tip.';
const kQrClaimNothing = 'Nothing to claim yet.';
const kQrClaimReady = 'Mined credit is ready to claim.';
const kQrClaimOnTheWay = 'Your claim is with the node. Spendable grows when the chain shows it and an anchor holds it.';
const kQrClaimDone = 'Claimed. The node has it. Spendable grows when the chain shows it and an anchor holds it.';
const kQrClaimProving = 'Building the proof on this device. This takes about fifteen seconds.';
const kQrClaimNotAtTip = 'The wallet is still reading the chain. Claim when it says CONNECTED.';
const kQrClaimTooSmall = 'The credit is smaller than the levy. Wait for more.';
const kQrClaimNoProver = 'This build has no prover for this device.';
const kQrClaimProofFailed = 'The proof could not be built on this device. Nothing was claimed.';
const kQrClaimNodeTakesNone = 'The node this wallet follows does not take claims yet. Nothing was claimed.';
const kQrClaimNodeWait = 'The node asks you to wait a few seconds. Claim again then.';
const kQrClaimNoAnswer = 'The node did not answer in time. Check Claimable before you claim again.';

/// The line under the Claim button before a claim is asked for.
String qrClaimStatusLine(BigInt? claimable) {
  if (claimable == null) return kQrClaimNotKnown;
  if (claimable == BigInt.zero) return kQrClaimNothing;
  return kQrClaimReady;
}

/// The line the control shows for a refusal (a QrError reason).
String qrClaimFaultLine(String reason) {
  switch (reason) {
    case 'qr_claim_none':
      return kQrClaimNothing;
    case 'qr_claim_not_at_tip':
    case 'qr_claim_no_anchor':
      return kQrClaimNotAtTip;
    case 'qr_claim_funds':
      return kQrClaimTooSmall;
    case 'qr_prover_missing':
      return kQrClaimNoProver;
    case 'qr_send_no_node':
    case 'qr_claim_refused:wallet_submit_off':
    case 'qr_wallet_closed':
    case 'qr_wallet_answer':
      return kQrClaimNodeTakesNone;
    case 'qr_claim_refused:wallet_submit_rate':
      return kQrClaimNodeWait;
  }
  if (reason.startsWith('qr_prover_')) return kQrClaimProofFailed;
  if (reason.startsWith('qr_claim_refused:')) return 'The node refused this claim (${reason.substring('qr_claim_refused:'.length)}).';
  return 'The claim could not be built ($reason). Nothing was claimed.';
}

class QrClaimPanel extends StatefulWidget {
  const QrClaimPanel({super.key, required this.controller, required this.book, required this.prove});

  final QrWalletController controller;

  /// The network the claim is for.
  final Uint8List book;

  /// The prover: its input file in, the proof out.
  final Future<Uint8List> Function(Map<String, Object?> inputs) prove;

  @override
  State<QrClaimPanel> createState() => _QrClaimPanelState();
}

class _QrClaimPanelState extends State<QrClaimPanel> {
  bool _claiming = false;
  String? _line;

  @override
  void initState() {
    super.initState();
    widget.controller.addListener(_changed);
  }

  @override
  void didUpdateWidget(QrClaimPanel old) {
    super.didUpdateWidget(old);
    if (old.controller != widget.controller) {
      old.controller.removeListener(_changed);
      widget.controller.addListener(_changed);
    }
  }

  @override
  void dispose() {
    widget.controller.removeListener(_changed);
    super.dispose();
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  Future<void> _claim() async {
    if (_claiming) return;
    setState(() {
      _claiming = true;
      _line = kQrClaimProving;
    });
    String line;
    try {
      await widget.controller.claim(fee: kQrSendLevy, book: widget.book, prove: widget.prove);
      line = kQrClaimDone;
    } on QrError catch (e) {
      line = qrClaimFaultLine(e.reason);
    } on TimeoutException {
      line = kQrClaimNoAnswer;
    } catch (_) {
      line = qrClaimFaultLine('unknown');
    }
    if (!mounted) return;
    setState(() {
      _claiming = false;
      _line = line;
    });
  }

  @override
  Widget build(BuildContext context) {
    final c = widget.controller;
    final left = c.claimableLeft;
    final can = !_claiming && left != null && left > BigInt.zero;
    final waiting = left != null && left == BigInt.zero && (c.claimable ?? BigInt.zero) > BigInt.zero;
    final line = _line ?? (waiting ? kQrClaimOnTheWay : qrClaimStatusLine(c.claimable));
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        FilledButton(
          key: const Key('qr-flux-claim'),
          onPressed: can ? () => unawaited(_claim()) : null,
          child: Text(_claiming ? 'Claiming' : 'Claim'),
        ),
        const SizedBox(height: 4),
        Text(line, key: const Key('qr-flux-claim-status')),
      ],
    );
  }
}
