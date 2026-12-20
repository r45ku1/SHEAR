// The wallet's claim rule (wallet policy, not a chain rule): when the shares a wallet has been
// credited are worth a claim. A claim is one large proof whatever it holds, so a wallet that
// claimed each share as it came would fill blocks with claims of one share. The wallet waits
// until it can fill a claim, every slot a real share, or until its oldest share has waited the
// age cap; then it waits a few blocks more, a number that only the wallet knows, so that
// wallets do not all claim in the block where a rule is first met and a claim does not say
// when its shares were credited.
//
// Nothing here builds, proves or sends a claim, and nothing here is a figure the wallet shows.
import 'dart:typed_data';

import 'qr_keys.dart';
import 'qr_suite.dart';

/// Blocks in a day at one block every 90 seconds.
const int qrBlocksADay = 960;

/// A share that has waited this long is claimed with whatever else is held: thirty days.
const int qrClaimAgeCapBlocks = 30 * qrBlocksADay;

/// A due claim waits a further 0 to [qrClaimSpreadBlocks] - 1 blocks.
const int qrClaimSpreadBlocks = 96;

/// A credited share the wallet can claim: the anchor holds it and no block has collected it.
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
/// the wallet can claim at [height] (the last block read). [delay] gives the wallet's own wait
/// for a claim whose oldest share is the one it is given: 0 to [qrClaimSpreadBlocks] - 1.
List<QrClaimableShare>? qrClaimDue({
  required List<QrClaimableShare> held,
  required int height,
  required int Function(QrClaimableShare oldest) delay,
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
  final wait = delay(batch.first);
  if (wait < 0 || wait >= qrClaimSpreadBlocks) throw QrError('qr_claim_delay');
  return height >= ready + wait ? batch : null;
}
