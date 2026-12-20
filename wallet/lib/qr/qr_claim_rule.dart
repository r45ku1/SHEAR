// The wallet's claim rule (wallet policy, not a chain rule): when the shares a wallet has been
// credited are worth a claim. A claim is one large proof whatever it holds, so a wallet that
// claimed each share as it came would fill blocks with claims of one share. Two cases:
//   - a full claim, 26 shares ([qrClaimSlots]), is due at once: in the block that credited the
//     share filling its last slot;
//   - fewer shares are due once the oldest of them has waited the age cap, 28 hours of blocks
//     ([qrClaimAgeCapBlocks], 1,120 blocks at 90 seconds a block).
// There is no further wait. The user can still claim at any time with the Claim control.
//
// Nothing here builds, proves or sends a claim, and nothing here is a figure the wallet shows.
import 'dart:typed_data';

import 'qr_keys.dart';

/// Blocks in a day at one block every 90 seconds.
const int qrBlocksADay = 960;

/// A share that has waited this long is claimed with whatever else is held: 28 hours, 1,120 blocks.
const int qrClaimAgeCapBlocks = 28 * qrBlocksADay ~/ 24;

/// A credited share the wallet can claim: the claim tree as the last block read left it holds it
/// and no block has collected it.
class QrClaimableShare {
  QrClaimableShare({required this.commitment, required this.amount, required this.position, required this.height});

  final Uint8List commitment;
  final BigInt amount;

  /// Its leaf in the claim tree.
  final int position;

  /// The block that credited it.
  final int height;
}

/// The shares to claim now, oldest first, or null when the wallet waits. [held] is every share
/// the wallet can claim at [height] (the last block read).
List<QrClaimableShare>? qrClaimDue({
  required List<QrClaimableShare> held,
  required int height,
}) {
  if (held.isEmpty) return null;
  final sorted = List<QrClaimableShare>.of(held)..sort((a, b) => a.position.compareTo(b.position));
  final List<QrClaimableShare> batch;
  final int ready;
  if (sorted.length >= qrClaimSlots) {
    // A full claim: ready from the block that credited the share filling its last slot.
    batch = sorted.sublist(0, qrClaimSlots);
    ready = batch.last.height;
  } else {
    batch = sorted;
    ready = sorted.first.height + qrClaimAgeCapBlocks;
  }
  return height >= ready ? batch : null;
}
