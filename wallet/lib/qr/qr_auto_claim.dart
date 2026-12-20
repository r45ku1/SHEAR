// Mined credit claimed by the wallet itself (Owner ruling C-1205). A user who has said that the
// wallet mined does not have to press Claim: while the wallet is open and at the tip, whatever
// the chain shows as Claimable is claimed, up to 26 shares a claim (qr_claim_build.dart), until
// none is left. The claim is the same one the Claim control makes: built from the wallet's own
// credited shares, proved on the device, handed to the node the wallet follows. Spendable moves
// only when the chain confirms the claim (C-519); nothing is painted here.
//
// Off unless the user has said yes: a wallet that never mined builds no claim by itself.
import 'dart:async';

import 'qr_wallet_controller.dart';

/// The question on the first screen, in Flux and in Closure.
const String kQrMinedPrompt = 'Has this wallet mined?';

/// What saying yes does, under the switch.
const String kQrMinedAbout =
    'When this is on, the wallet asks your pool for your miner\'s shares and claims them by itself. They reach Spendable when the chain confirms the claim. '
    'When it is off, the wallet asks no pool for shares and claims nothing by itself.';

/// Shown in Flux while the switch is on.
const String kQrMinedOnLine = 'Mined shares are picked up and claimed by this wallet itself.';

/// A claim that failed is not made again for this many blocks while its shares are still the
/// next to be claimed: a claim costs a proof, and a node that refused one will refuse the same
/// one again.
const int kQrAutoClaimRetryBlocks = 10;

/// Claims what is Claimable whenever the open wallet shows some, while it is switched on.
class QrAutoClaim {
  QrAutoClaim({required this.controller, required this.claim, required this.levy, this.retryBlocks = kQrAutoClaimRetryBlocks}) {
    controller.addListener(look);
  }

  final QrWalletController controller;

  /// One claim of the wallet's oldest unclaimed shares (QrWalletController.claim).
  final Future<void> Function() claim;

  /// The levy one claim pays. Claimable that does not exceed it is not worth a claim.
  final BigInt levy;
  final int retryBlocks;

  bool _on = false, _busy = false, _closed = false;
  int? _failedAt;

  /// The shares of the claim that failed, by their places among the credits.
  Set<int> _failedShares = const {};

  /// Claims handed to the node since the wallet was opened.
  int claims = 0;

  bool get on => _on;

  /// Switch it on or off. Safe to call on every build: nothing happens unless it changed.
  void set(bool on) {
    if (_closed || on == _on) return;
    _on = on;
    if (on) scheduleMicrotask(look);
  }

  /// Claim now if there is something to claim. Called at every change of the wallet.
  void look() {
    if (!_on || _busy || _closed) return;
    // Null while the wallet is not at the tip: nothing is claimed on a figure that is not known.
    final left = controller.claimableLeft;
    if (left == null || left <= levy) return;
    final height = controller.sync.ledger.height;
    final next = controller.claimNext.toSet();
    final failedAt = _failedAt;
    // The claim that failed would be made again while every share of it is still among the
    // next ones: a share that came in since does not make it another claim.
    if (failedAt != null && (height - failedAt).abs() < retryBlocks && next.containsAll(_failedShares)) return;
    _busy = true;
    unawaited(_run(next, height));
  }

  Future<void> _run(Set<int> shares, int height) async {
    try {
      await claim();
      claims += 1;
      _failedAt = null;
      _failedShares = const {};
    } catch (_) {
      // Told by the Claim control when the user asks; here it waits for the chain to move on.
      _failedAt = height;
      _failedShares = shares;
    } finally {
      _busy = false;
    }
    // More than one claim's worth of shares: the next claim takes the next ones.
    if (!_closed) scheduleMicrotask(look);
  }

  void dispose() {
    _closed = true;
    controller.removeListener(look);
  }
}
