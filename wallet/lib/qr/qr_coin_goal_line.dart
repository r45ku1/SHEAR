// The line the Send form and the Vortex panel show while the wallet merges coins for a send or a
// lock (qr_coin_plan.dart; Owner rulings of 21 Dec 2026), with a button to stop the merging.
// The coins merged so far stay the wallet's own. Under it, what the wallet says of a send, a lock or a
// merge the node did not answer, and of one no block took (qrHoldLine); and of what was not finished when
// the wallet was closed, until it is dismissed (qrUnfinishedLine).
import 'dart:async';

import 'package:flutter/material.dart';

import 'qr_wallet_controller.dart';

/// On a phone, while something the user asked for is proved: what closing the wallet does then.
const kQrProofPhoneLine =
    'Keep the wallet open while the proof is made. If you swipe the wallet away before the proof is done, it is not sent, and the wallet says so when you open it again.';

/// [kQrProofPhoneLine], or null when nothing is being proved that the wallet would say so of: a merge or a
/// queued vote, which it makes by itself, it makes again after the next open.
String? qrProofPhoneLine(QrWalletController c) => c.provesAsked ? kQrProofPhoneLine : null;

/// What the user asked for that did not go (qrUnfinishedLine), of `kinds` when given, with a button that
/// takes the line away for good.
class QrUnfinishedLine extends StatelessWidget {
  const QrUnfinishedLine({super.key, required this.controller, this.kinds});

  final QrWalletController controller;
  final Set<String>? kinds;

  @override
  Widget build(BuildContext context) {
    final line = qrUnfinishedLine(controller, kinds: kinds);
    if (line == null) return const SizedBox.shrink();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const SizedBox(height: 8),
        Text(line, key: const Key('coin-unfinished')),
        TextButton(key: const Key('coin-unfinished-dismiss'), onPressed: () => unawaited(controller.dismissUnfinished(kinds: kinds)), child: const Text('Dismiss')),
      ],
    );
  }
}

class QrCoinGoalLine extends StatelessWidget {
  const QrCoinGoalLine({super.key, required this.controller, this.phone = false});

  final QrWalletController? controller;

  /// A phone, where a wallet that is swiped away is closed at once.
  final bool phone;

  @override
  Widget build(BuildContext context) {
    final c = controller;
    // The hold first: it lets go what has lapsed, and the goal's line then says that too.
    final held = c == null ? null : qrHoldLine(c);
    final line = c == null ? null : qrCoinGoalLine(c);
    final proving = c == null || !phone ? null : qrProofPhoneLine(c);
    // A claim of mined credit has its own place, under Claimable (qr_claim_panel.dart).
    const kinds = {'send', 'lock', 'vote', 'claim', 'withdraw'};
    final left = c != null && c.unfinished.any((u) => kinds.contains(u.kind));
    if (c == null || (line == null && held == null && proving == null && !left)) return const SizedBox.shrink();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (proving != null) ...[
          const SizedBox(height: 8),
          Text(proving, key: const Key('coin-proving-phone')),
        ],
        if (left) QrUnfinishedLine(controller: c, kinds: kinds),
        if (line != null) ...[
          const SizedBox(height: 8),
          Text(line, key: const Key('coin-goal')),
        ],
        if (c.coinGoal != null)
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton(key: const Key('coin-goal-stop'), onPressed: () => c.cancelCoinGoal(), child: const Text('Stop merging')),
          ),
        if (held != null) ...[
          const SizedBox(height: 8),
          Text(held, key: const Key('coin-hold')),
        ],
      ],
    );
  }
}
