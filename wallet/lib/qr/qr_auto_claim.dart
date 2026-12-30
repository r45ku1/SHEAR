// Mined credit claimed by the wallet itself (Owner ruling C-1205). A user who has said that the
// wallet mined does not have to press Claim: while the wallet is open and at the tip, it claims
// by the wallet's claim rule (qr_claim_rule.dart): a full set of 26 shares at once, and a smaller
// set once its oldest share has waited the age cap (1,120 blocks, 28 hours). Shares of a claim
// already on its way are not counted, so with more than 26 the next full set is claimed as soon
// as the last one is handed in, until fewer than 26 are left. The claim is the same one the
// Claim control makes: built from the wallet's own credited shares (its oldest not on their way,
// up to 26: the set the rule names), proved on the device, handed to the node the wallet
// follows. The Claim control claims whatever is Claimable at any time. Spendable moves only when
// the chain confirms the claim (C-519); nothing is painted here.
//
// Off unless the user has said yes: a wallet that never mined builds no claim by itself.
import 'dart:async';

import 'qr_claim_rule.dart';
import 'qr_hold.dart' show qrHandInRefused;
import 'qr_suite.dart' show QrError;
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
/// one again. The shares of a claim a node refused are held while it may land, and the next ones wait as
/// long.
const int kQrAutoClaimRetryBlocks = 10;

/// Claims the set the claim rule has due whenever the open wallet has one, while it is switched on.
class QrAutoClaim {
  QrAutoClaim({required this.controller, required this.claim, required this.levy, this.retryBlocks = kQrAutoClaimRetryBlocks}) {
    controller.addListener(look);
  }

  final QrWalletController controller;

  /// One claim of the wallet's oldest unclaimed shares (QrWalletController.claim).
  final Future<void> Function() claim;

  /// The levy one claim pays. A due set that does not exceed it is not worth a claim.
  final BigInt levy;
  final int retryBlocks;

  bool _on = false, _busy = false, _closed = false;
  int? _failedAt;

  /// The shares of the claim that failed, by their places among the credits.
  Set<int> _failedShares = const {};

  /// Whether a node refused it.
  bool _refused = false;

  /// Claims handed to the node since the wallet was opened.
  int claims = 0;

  bool get on => _on;

  /// Switch it on or off. Safe to call on every build: nothing happens unless it changed.
  void set(bool on) {
    if (_closed || on == _on) return;
    _on = on;
    if (on) scheduleMicrotask(look);
  }

  /// The set the claim rule has due now, oldest first, among the shares not on their way: the
  /// set the next claim takes ([QrWalletController.claimNext]); null when the rule waits or the
  /// wallet is not at the tip. One pass over the credits: called at a change of the wallet, not
  /// at every frame.
  List<QrClaimableShare>? get due {
    final next = controller.claimNext;
    if (next.isEmpty) return null;
    final ledger = controller.sync.ledger;
    final wanted = next.toSet();
    // claimNext is the oldest shares not on their way, up to a full set: the rule over these is
    // the rule over all of them (a full set is the oldest 26; fewer are all that are left).
    final held = [for (final s in ledger.claimableShares) if (wanted.contains(s.position)) s];
    return qrClaimDue(held: held, height: ledger.height);
  }

  /// Claim now if the claim rule has a set due. Called at every change of the wallet.
  void look() {
    // Stop was pressed: nothing is claimed by itself until Claim is, or the wallet is opened again.
    if (!_on || _busy || _closed || controller.claimsHeld) return;
    // Null while the wallet is not at the tip: nothing is claimed on a figure that is not known.
    final left = controller.claimableLeft;
    if (left == null || left <= levy) return;
    final batch = due;
    if (batch == null) return;
    // A set worth no more than the levy would mint nothing: it waits for more shares.
    if (batch.fold(BigInt.zero, (sum, s) => sum + s.amount) <= levy) return;
    final height = controller.sync.ledger.height;
    final next = {for (final s in batch) s.position};
    final failedAt = _failedAt;
    // The claim that failed would be made again while every share of it is still among the
    // next ones: a share that came in since does not make it another claim.
    if (failedAt != null && (height - failedAt).abs() < retryBlocks && (_refused || next.containsAll(_failedShares))) return;
    _busy = true;
    unawaited(_run(next, height));
  }

  Future<void> _run(Set<int> shares, int height) async {
    try {
      await claim();
      claims += 1;
      _failedAt = null;
      _failedShares = const {};
    } catch (e) {
      // Told by the Claim control when the user asks; here it waits for the chain to move on.
      _failedAt = height;
      _failedShares = shares;
      _refused = e is QrError && e.reason == qrHandInRefused;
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
