// What waits to be Spendable, on the Continuum home card (Owner orders, 21 Dec 2026): one row a
// block that holds coin of this wallet no anchor holds yet, oldest first, in an aligned table.
// Each row has the ring of the old chain's Pending rows (ConfirmVortex: one point lights per
// confirmation, the core at the ninth), the amount, right-aligned, and the exact count of blocks
// until the coin is Spendable: nine confirmations and then the next anchor, which comes every 8
// blocks (qrBlocksUntilHeld). The rows are read from the chain's blocks (QrWalletLedger
// .waitingByBlock) and move no figure. Nothing is drawn away from the tip. Checked by
// test/qr_pending_change_test.dart (the Continuum screen) and test/qr_anchor_countdown_test.dart.
import 'package:flutter/material.dart';

import '../she_figure.dart';
import '../shear_confirm_pie.dart';
import '../shear_theme.dart';
import '../shear_units.dart';
import 'qr_wallet_controller.dart';
import 'qr_wallet_ledger.dart' show qrAnchorMinDepth;

/// The second line of a row: its block and its confirmations, up to nine.
String qrWaitingBlockLine(int height, int confirmations) {
  final c = confirmations < qrAnchorMinDepth ? confirmations : qrAnchorMinDepth;
  return 'block $height · $c/$qrAnchorMinDepth confirmations';
}

/// On a screen narrower than this (a phone held upright, 360 dp and the like) the table stacks
/// each row's amount, countdown and block. By the screen, not the table's own room: the desktop
/// card sizes its panes by their intrinsic height, which a LayoutBuilder cannot give.
const double qrWaitingTableNarrow = 480;

class QrWaitingTable extends StatelessWidget {
  const QrWaitingTable({super.key, required this.controller});

  final QrWalletController controller;

  @override
  Widget build(BuildContext context) {
    if (controller.phase != QrWalletPhase.atTip) return const SizedBox.shrink();
    final rows = controller.sync.ledger.waitingByBlock;
    if (rows.isEmpty) return const SizedBox.shrink();
    final muted = shearMutedOf(context);
    Widget ring(int i, int confirmations) => Padding(
          padding: const EdgeInsets.symmetric(vertical: 4),
          child: Align(
            alignment: Alignment.centerLeft,
            child: ConfirmVortex(
              key: Key('qr-pending-ring-$i'),
              filled: confirmations < qrAnchorMinDepth ? confirmations : qrAnchorMinDepth,
              need: qrAnchorMinDepth,
              size: 28,
            ),
          ),
        );
    Widget amount(int i, BigInt value) => SheText(
          '${sheText(value)} SHE',
          key: Key('qr-pending-amount-$i'),
          style: const TextStyle(fontSize: 13, fontFeatures: [FontFeature.tabularFigures()]),
        );
    // A coin the wallet merged for a send or lock it is still merging for is kept for that: it
    // will not be Spendable when its anchor comes, and the row does not say it will.
    final kept = controller.coinKeptByBlock;
    Widget left(int i, int blocks, int height, BigInt value) => SheText(qrWaitingLeftLine(value, kept[height] ?? BigInt.zero, blocks),
        key: Key('qr-pending-left-$i'), style: const TextStyle(fontSize: 13));
    Widget block(int i, int height, int confirmations) => SheText(
          qrWaitingBlockLine(height, confirmations),
          key: Key('qr-pending-block-$i'),
          style: TextStyle(color: muted, fontSize: 11),
        );
    final narrow = MediaQuery.sizeOf(context).width < qrWaitingTableNarrow;
    return Padding(
      padding: const EdgeInsets.only(top: 6),
      child: Builder(builder: (context) {
        // A narrow phone: the ring, and its amount, countdown and block one under the other, so
        // no line is cut short. Wider: the amounts right-aligned in a column of their own.
        if (narrow) {
          return Table(
            key: const Key('qr-pending-table'),
            defaultVerticalAlignment: TableCellVerticalAlignment.middle,
            columnWidths: const {0: FixedColumnWidth(36), 1: FlexColumnWidth()},
            children: [
              for (final (i, e) in rows.indexed)
                TableRow(children: [
                  ring(i, e.confirmations),
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [amount(i, e.value), left(i, e.blocksLeft, e.height, e.value), block(i, e.height, e.confirmations)],
                  ),
                ]),
            ],
          );
        }
        return Table(
          key: const Key('qr-pending-table'),
          defaultVerticalAlignment: TableCellVerticalAlignment.middle,
          columnWidths: const {
            0: FixedColumnWidth(36),
            1: IntrinsicColumnWidth(),
            2: FixedColumnWidth(16),
            3: FlexColumnWidth(),
          },
          children: [
            for (final (i, e) in rows.indexed)
              TableRow(children: [
                ring(i, e.confirmations),
                Align(alignment: Alignment.centerRight, child: amount(i, e.value)),
                const SizedBox.shrink(),
                Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [left(i, e.blocksLeft, e.height, e.value), block(i, e.height, e.confirmations)],
                ),
              ]),
          ],
        );
      }),
    );
  }
}
