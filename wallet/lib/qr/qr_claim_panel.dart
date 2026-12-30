// The Claim control under Flux on the new chain (order C-1141). It is always shown. A tap has the
// open wallet claim all of Claimable (QrWalletController.claimAll): as many claims of 26 shares as
// it takes, each proved on this device and handed to the node it follows, all for the next block
// (Owner report and ruling, 21 Dec 2026: one tap once claimed only a piece). The line under it
// says what became of them in plain words: while they wait for their block, "Claimed X SHE,
// waiting for a block". The Claimable figure leaves their shares out from the tap; Pending is the
// chain's alone (C-519) and shows the claimed coins when their block comes.
import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';

import 'qr_coin_goal_line.dart' show QrUnfinishedLine, kQrProofPhoneLine;
import 'qr_hold.dart' show qrHandInKept, qrHandInRefused, qrMayHaveLanded;
import 'qr_send_panel.dart' show kQrSendLevy;
import 'qr_suite.dart';
import 'qr_wallet_controller.dart';

const kQrClaimNotKnown = 'Claimable is not known until the wallet is at the tip.';
const kQrClaimNothing = 'Nothing to claim yet.';
/// While mined credit is held for a record of the wallet's own that does not read.
const String kQrClaimNoRecord = 'The wallet can not read its own record of an earlier transaction, which may have been a claim. Mined credit can be claimed once that is settled.';
const kQrClaimReady = 'Mined credit is ready to claim.';
const kQrClaimProving = 'Building the proof on this device. This takes about fifteen seconds.';

/// While one tap's claims are proved, one after another.
String qrClaimProvingLine(int done, int all) =>
    all <= 1 ? kQrClaimProving : 'Building the proofs on this device: claim ${done + 1} of $all. Each takes about fifteen seconds.';
/// After Stop, while the wallet claims by itself: until Claim is pressed or the wallet is opened again.
const String kQrClaimOwnHeld = 'Stopped. This wallet claims nothing by itself until you press Claim or open it again.';

/// A run of claims that ended below the tip.
const String kQrClaimFellBehind = 'The rest was not claimed: the wallet fell behind the chain. Press Claim again when it says CONNECTED.';
/// Once Stop is pressed, until the claim in progress is done.
const kQrClaimStopping = 'Stopping once this claim is done.';
const kQrClaimNotAtTip = 'The wallet is still reading the chain. Claim when it says CONNECTED.';
const kQrClaimTooSmall = 'The credit is smaller than the levy. Wait for more.';
const kQrClaimNoProver = 'This build has no prover for this device.';
const kQrClaimProofFailed = 'The proof could not be built on this device. Nothing was claimed.';
const kQrClaimNodeTakesNone = 'The node this wallet follows does not take claims yet. Nothing was claimed.';
const kQrClaimLinkDropped = 'The link to the node dropped before it answered. The claim may still land: check Claimable and History before you claim again.';
const kQrClaimNoAnswer = 'The node did not answer in time. The claim may still land: check Claimable and History before you claim again.';
const kQrClaimFileFault = 'The wallet file could not be written, so the claim was not handed in. Nothing was claimed.';
const kQrClaimKept = 'No node has said yes to this claim. The wallet keeps it and looks after it by itself, also after it was closed.';
const kQrClaimRefused = 'A node refused this claim. It has left this wallet all the same and may still land, so its credit is held until that is settled.';
const kQrClaimUnreached = 'No node could be reached, so this claim was not handed in. Try again once the wallet is back at the tip.';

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
    case 'qr_send_unreached':
      return kQrClaimUnreached;
    case 'qr_send_no_node':
      return kQrClaimNodeTakesNone;
    // The link dropped under the hand-in: the node may hold the claim.
    case 'qr_wallet_closed':
    case 'qr_wallet_answer':
      return kQrClaimLinkDropped;
    case 'qr_wallet_file':
      return kQrClaimFileFault;
    case qrHandInKept:
      return kQrClaimKept;
    case qrHandInRefused:
      return kQrClaimRefused;
  }
  // Handed in, and no answer: never that nothing was claimed.
  if (qrMayHaveLanded(QrError(reason))) return kQrClaimNoAnswer;
  if (reason.startsWith('qr_prover_')) return kQrClaimProofFailed;
  return 'The claim could not be built ($reason). Nothing was claimed.';
}

/// The line for a later claim of one tap that did not go as the first did: one handed in with no
/// answer may still land, so it is not said that it could not be claimed.
String qrClaimRestLine(String fault) => fault == qrClaimBehind
    ? kQrClaimFellBehind
    : fault == qrHandInKept
    ? 'One more claim was made. ${qrClaimFaultLine(fault)}'
    : qrMayHaveLanded(QrError(fault))
        ? 'One more claim was handed in. ${qrClaimFaultLine(fault)}'
        : fault.startsWith('qr_prover_') && fault != 'qr_prover_missing'
            ? kQrClaimSomeUnproved
            : 'The rest could not be claimed now: ${qrClaimFaultLine(fault)}';

/// A proof in the middle of a run that could not be built: the others went.
const String kQrClaimSomeUnproved = 'Not every proof could be built on this device. What is still in Claimable can be claimed again.';

class QrClaimPanel extends StatefulWidget {
  const QrClaimPanel({super.key, required this.controller, required this.book, required this.prove, this.phone = false, this.own = false});

  final QrWalletController controller;

  /// A phone, where a wallet that is swiped away is closed at once.
  final bool phone;

  /// Whether the wallet claims by itself (qr_auto_claim.dart).
  final bool own;

  /// The network the claim is for.
  final Uint8List book;

  /// The prover: its input file in, the proof out.
  final Future<Uint8List> Function(Map<String, Object?> inputs) prove;

  @override
  State<QrClaimPanel> createState() => _QrClaimPanelState();
}

class _QrClaimPanelState extends State<QrClaimPanel> {
  // Whether this panel began the run that is on. One it did not begin (the page was left and entered again) is
  // shown all the same, and what came of it is said here once it is over.
  bool _mine = false, _met = false;
  bool get _claiming => _mine || widget.controller.claimsRunning;
  String? _line;

  // The claims [_line] speaks of, when it speaks of any.
  QrLineTxs? _lineTxs;

  @override
  void initState() {
    super.initState();
    widget.controller.addListener(_changed);
    _meet();
  }

  @override
  void didUpdateWidget(QrClaimPanel old) {
    super.didUpdateWidget(old);
    if (old.controller != widget.controller) {
      old.controller.removeListener(_changed);
      widget.controller.addListener(_changed);
      _met = false;
      _meet();
    }
  }

  // A run that was on before this panel was.
  void _meet() {
    if (_mine || _met || !widget.controller.claimsRunning) return;
    _met = true;
    _line = null;
    _lineTxs = QrLineTxs(widget.controller, const {'mined'});
  }

  @override
  void dispose() {
    widget.controller.removeListener(_changed);
    super.dispose();
  }

  void _changed() {
    if (!mounted) return;
    final c = widget.controller;
    setState(() {
      _meet();
      if (_met && !c.claimsRunning) {
        _met = false;
        final fault = c.claimFault;
        _line = fault == null ? null : (c.claimsMade == 0 ? qrClaimFaultLine(fault) : qrClaimRestLine(fault));
        _lineTxs?.done(c);
      }
      // That a claim may still land stands until that is settled.
      if (_lineTxs?.over(c) ?? false) _line = null;
      // What was left has been claimed since.
      if ((_line == kQrClaimSomeUnproved || _line == kQrClaimFellBehind) && c.claimable == BigInt.zero) _line = null;
    });
  }

  Future<void> _claim() async {
    if (_claiming) return;
    setState(() {
      _mine = true;
      _line = null;
      _lineTxs = null;
    });
    final txs = QrLineTxs(widget.controller, const {'mined'});
    String? line;
    try {
      await widget.controller.claimAll(
        fee: kQrSendLevy,
        book: widget.book,
        prove: widget.prove,
      );
      // The line follows the claims from here: "Claimed X SHE, waiting for a block" until their
      // block comes; a later claim that did not go is said after it.
      final fault = widget.controller.claimFault;
      line = fault == null ? null : qrClaimRestLine(fault);
    } on QrError catch (e) {
      line = qrClaimFaultLine(e.reason);
    } catch (e) {
      line = qrMayHaveLanded(e) ? kQrClaimNoAnswer : qrClaimFaultLine('unknown');
    }
    if (!mounted) return;
    setState(() {
      _mine = false;
      _line = line;
      _lineTxs = txs..done(widget.controller);
    });
  }

  @override
  Widget build(BuildContext context) {
    final c = widget.controller;
    final left = c.claimableLeft;
    final can = !_claiming && left != null && left > BigInt.zero;
    final claiming = qrClaimingLine(c);
    final status = claiming ?? (left == BigInt.zero && c.creditUnread ? kQrClaimNoRecord : qrClaimStatusLine(c.claimable));
    // While the line of the claims on their way says itself that one may still land, it is not said twice.
    final said = claiming != null && (_lineTxs?.held ?? false) ? null : _line;
    final at = c.claimProgress;
    final line = _claiming ? (at == null ? kQrClaimProving : qrClaimProvingLine(at.done, at.all)) : (said == null ? status : (claiming == null ? said : '$claiming $said'));
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        FilledButton(
          key: const Key('qr-flux-claim'),
          onPressed: can ? () => unawaited(_claim()) : null,
          child: Text(_claiming ? 'Claiming' : 'Claim'),
        ),
        if (_claiming)
          TextButton(
            key: const Key('qr-flux-claim-stop'),
            onPressed: c.claimsStopping ? null : c.stopClaims,
            child: const Text('Stop'),
          ),
        const SizedBox(height: 4),
        Text(_claiming && c.claimsStopping ? '$line $kQrClaimStopping' : line, key: const Key('qr-flux-claim-status')),
        if (widget.own && c.claimsHeld && !_claiming) const Text(kQrClaimOwnHeld, key: Key('qr-flux-claim-held')),
        if (widget.phone && c.claimBuilding > BigInt.zero) const Text(kQrProofPhoneLine, key: Key('qr-flux-claim-phone')),
        QrUnfinishedLine(controller: c, kinds: const {'mined'}),
      ],
    );
  }
}
