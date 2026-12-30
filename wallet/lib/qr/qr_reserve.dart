// The Reserve's rules as the wallet needs them (crypto/qr/lock.js, reserve_tx.js, reserve.js,
// params.js): the lock units, each network's Reserve clock, a lock's commitment, leaf, nullifier
// and ballot tags, and the terms a lock gets from the block it is made in.
import 'dart:typed_data';

import 'qr_suite.dart';

// qrLockOutputRho and qrReserveRho (the rho of what a lock transaction and a Reserve action
// make) are in qr_keys.dart, with the other rho rules.

/// The lock units in units of SHE (params.js RESERVE_LOCK_UNITS): pi SHE and 5.17 SHE.
final List<BigInt> qrLockUnits = List.unmodifiable([BigInt.parse('314159265358'), BigInt.parse('517000000000')]);

/// The votes a lock of each unit has on a ballot (Owner ruling C-1125).
const List<int> qrLockVotes = [1, 2];
const int qrLockSlotCount = 16;
const int qrLockChangeIndex = 16;
const int qrReservePeriods = 16;

/// A network's Reserve clock in blocks, and its rate in basis points an epoch (reserve.js).
class QrReserveNet {
  const QrReserveNet({required this.epochBlocks, required this.graceBlocks, required this.cutoffBlocks, required this.voteBlocks, required this.rateBps});
  final int epochBlocks;
  final int graceBlocks;
  final int cutoffBlocks;
  final int voteBlocks;
  final int rateBps;
  int get periodBlocks => epochBlocks ~/ qrReservePeriods;
}

const qrReserveTestnet = QrReserveNet(epochBlocks: 3840, graceBlocks: 80, cutoffBlocks: 480, voteBlocks: 3360, rateBps: 281);
const qrReserveMainnet = QrReserveNet(epochBlocks: 144000, graceBlocks: 1920, cutoffBlocks: 26880, voteBlocks: 117120, rateBps: 281);
const qrReserveRegtest = QrReserveNet(epochBlocks: 480, graceBlocks: 10, cutoffBlocks: 60, voteBlocks: 420, rateBps: 281);

/// The Reserve settings of the network called `name`. A name that is not a network has none.
QrReserveNet qrReserveSettings(String name) {
  switch (name) {
    case 'shear-testnet-q1':
      return qrReserveTestnet;
    case 'shear-mainnet-q1':
      return qrReserveMainnet;
    case 'shear-regtest-q1':
      return qrReserveRegtest;
  }
  throw QrError('qr_reserve_net');
}

/// The terms of a lock made in block `block` of Reserve epoch `epoch` (block 1 is the epoch's
/// first): the first epoch it may be withdrawn in, and the first period it is held for in full
/// (reserve.js lockTerms; periods are numbered 16 an epoch).
({int unlock, int next}) qrLockTerms(int epoch, int block, QrReserveNet net) {
  if (epoch < 0) throw QrError('qr_reserve_epoch');
  if (block < 1 || block > net.epochBlocks) throw QrError('qr_reserve_height');
  final at = block - 1;
  final period = at ~/ net.periodBlocks + 1;
  final grace = at < net.graceBlocks;
  final cutoff = at >= net.epochBlocks - net.cutoffBlocks;
  final int firstEpoch, firstPeriod;
  if (grace) {
    firstEpoch = 0;
    firstPeriod = 1;
  } else if (cutoff || period == qrReservePeriods) {
    firstEpoch = 1;
    firstPeriod = 1;
  } else {
    firstEpoch = 0;
    firstPeriod = period + 1;
  }
  return (unlock: epoch + 1, next: (epoch + firstEpoch) * qrReservePeriods + firstPeriod - 1);
}

/// The locked return of one lock of `unit` for one full period at `bps`, rounded down.
BigInt qrPeriodReturn(BigInt unit, int bps) {
  if (!qrLockUnits.contains(unit)) throw QrError('qr_lock_unit');
  if (bps < 0 || bps > 10000) throw QrError('qr_reserve_rate');
  return unit * BigInt.from(bps) ~/ BigInt.from(10000 * qrReservePeriods);
}

Uint8List _u64(int n, String what) => qrU64le(BigInt.from(n), what);

/// A lock commitment: its own domain, so a lock is never a money note.
Uint8List qrLockCommit({required BigInt value, required Uint8List addr, required Uint8List rho, required Uint8List r}) =>
    qrH('lockCm', [qrU64le(value, 'value'), qrNeed48(addr, 'addr'), qrNeed48(rho, 'rho'), qrNeed32(r, 'r')]);

/// A leaf of the lock tree: the commitment, the lock's id, its unlock epoch, its next period.
Uint8List qrLockLeaf(Uint8List cm, Uint8List id, int unlock, int next) =>
    qrH('lockLeaf', [qrNeed48(cm, 'lockCm'), qrNeed48(id, 'lock_id'), _u64(unlock, 'unlock'), _u64(next, 'next')]);

Uint8List qrLockNullifier(Uint8List nk, Uint8List rho) => qrH('lockNf', [qrNeed48(nk, 'nk'), qrNeed48(rho, 'rho')]);

/// A tag a lock has on the ballot whose votes name `epoch`; `second`: the second tag of a lock
/// of 5.17 SHE.
Uint8List qrBallotTag(Uint8List sk, Uint8List id, int epoch, {bool second = false}) =>
    qrH(second ? 'ballotTag2' : 'ballotTag', [qrNeed48(sk, 'sk'), qrNeed48(id, 'lock_id'), _u64(epoch, 'epoch')]);

/// Which of the two ballot tags of a lock of 5.17 SHE this wallet shows first on the ballot that names
/// `epoch`: true for the second. One bit under the nullifier key, so it is the same for the whole ballot
/// whatever becomes of a hand-in, after a restart and from the seed alone; and nobody without the key can
/// work it out from the tag, which is public. The hash is the wallet-only one of [qrLockBlind]: a tag is
/// never a commitment's rho.
bool qrVoteSecondFirst({required Uint8List sk, required Uint8List nk, required Uint8List id, required int epoch}) =>
    qrLockBlind(nk, qrBallotTag(sk, id, epoch)).first & 1 == 1;

/// The blinding this wallet gives a lock commitment of its own (lock.js lockBlind): fixed by its
/// nullifier key and the commitment's rho, so it finds its locks again from its seed alone.
Uint8List qrLockBlind(Uint8List nk, Uint8List rho) => Uint8List.fromList(qrH('lockBlind', [qrNeed48(nk, 'nk'), qrNeed48(rho, 'rho')]).sublist(0, 32));

/// A withdrawal ends a lock; what it has not claimed of ended periods would be given up.
const String kQrWithdrawNotSent =
    'Your withdrawal was not sent. A period has ended since, and withdrawing now would give up its locked return. Claim the return first, then withdraw again.';

/// Said at the press, or right before the hand-in.
const String kQrWithdrawClaimFirst =
    'Make the stake claims first. A withdrawal ends a lock, and the locked return of an ended period that was not claimed is given up.';
