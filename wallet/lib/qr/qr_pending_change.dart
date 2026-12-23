// The pending-change line on Continuum (Owner report, 20 Dec 2026): a send or a lock spends a
// whole note, and Spendable leaves that note out at once (C-1223 P8). The part of it that comes
// back as change is shown here, one line under the figures, from that same moment until a block
// holds the transaction: "Pending change: <amount> SHE · being sent" while it is proved and handed
// in, then "· waiting for block" once a node has taken it, or "· may still land" when it was handed
// in and no answer came (Owner decision, 22 Dec 2026: its coins stay held until no block can hold
// it). From that block on it is the chain's own Pending figure, and this line has gone (QrWalletController.handedTxs). The line is no figure: it
// adds to no sum and is never shown in or above Spendable. An amount that is not known makes no
// line. Checked by test/qr_pending_change_test.dart.
import 'package:flutter/material.dart';

import '../she_figure.dart';
import '../shear_theme.dart';
import '../shear_units.dart';
import 'qr_wallet_controller.dart' show QrHandedState, QrHandedTx;

/// The key of the line on the Continuum screen.
const Key kQrPendingChangeKey = Key('continuum-pending-change');

/// The line for `total` units of change on `waiting` transactions a node took, `building`
/// transactions still being sent and `unanswered` ones handed in with no answer; null when there is
/// none, or the total is not known (never a 0 painted).
String? qrPendingChangeText(BigInt? total, {int waiting = 0, int building = 0, int unanswered = 0}) {
  final count = waiting + building + unanswered;
  if (total == null || total <= BigInt.zero || count < 1 || waiting < 0 || building < 0 || unanswered < 0) return null;
  final String where;
  if (count == 1) {
    where = waiting == 1 ? 'waiting for block' : (building == 1 ? 'being sent' : 'may still land');
  } else if (waiting == count) {
    where = '$count transactions waiting for block';
  } else if (building == count) {
    where = '$count transactions being sent';
  } else {
    where = '$count transactions on their way';
  }
  return 'Pending change: ${sheText(total)} SHE · $where';
}

/// The line for the wallet's transactions on their way: the change of those that bring change back.
String? qrPendingChangeLineOf(List<QrHandedTx> handed) {
  var total = BigInt.zero;
  var waiting = 0, building = 0, unanswered = 0;
  for (final t in handed) {
    if (t.change <= BigInt.zero) continue;
    total += t.change;
    if (t.state == QrHandedState.waiting) {
      waiting += 1;
    } else if (t.state == QrHandedState.unanswered) {
      unanswered += 1;
    } else {
      building += 1;
    }
  }
  return qrPendingChangeText(total, waiting: waiting, building: building, unanswered: unanswered);
}

/// The line under the Continuum figures, in the muted secondary style of the Pending and
/// Anchoring lines, the last two decimals small (SheText); nothing when no change is on its way.
class QrPendingChangeLine extends StatelessWidget {
  const QrPendingChangeLine({super.key, required this.handed});

  /// QrWalletController.handedTxs.
  final List<QrHandedTx> handed;

  @override
  Widget build(BuildContext context) {
    final line = qrPendingChangeLineOf(handed);
    if (line == null) return const SizedBox.shrink();
    return SheText(line, key: kQrPendingChangeKey, style: TextStyle(color: shearMutedOf(context), fontSize: 13));
  }
}
