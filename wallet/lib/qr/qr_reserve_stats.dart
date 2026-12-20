// Live figures of the wallet's locks for Vortex -> The Reserve (Owner order C-1271), worked out
// from the wallet's own lock book and the blocks it has read, and nothing else (C-519): a wallet
// that reads the chain again from its seed alone shows the same figures. None of them is part of
// Spendable or of any other figure.
//
// The rules (Technical Paper section 10; crypto/qr/reserve.js and ledger.js):
// - A lock accrues one period's locked return for each full period it is held for; nothing
//   accrues for part of a period, and nothing while an epoch waits for its first lock deposit.
// - The return of one full period is fixed for the whole epoch before it begins (reserve.js
//   periodReturnRho; qr_reserve.dart qrPeriodReturn). So what a lock held for the period that
//   runs will have to claim when that period ends is known exactly now; it is shown as the
//   return building this period, and it is ready to claim only once the period has ended (a
//   withdrawal before then, possible only for a lock already unlocked, gives it up).
// - A stake claim mints one ended period of one lock (ledger.js reserveMint): the lock's next
//   period moves on by one. What is ready to claim is every ended period each lock has not
//   claimed yet, through the epochs in order: what the wallet's stake claims built one after
//   another mint (qr_reserve_build.dart qrBuildReserve).
// - Blocks to the end of a period or an epoch are exact from heights; the time is about: the
//   chain's target of one block every 90 s, counted from the last block's time.
import 'qr_lock_book.dart';
import 'qr_reserve.dart';

/// The chain's target time between blocks (difficulty.js; qr_header_check.dart).
const int qrTargetBlockMs = 90000;

/// One lock of the wallet, as the figures count it.
class QrReserveLockStats {
  const QrReserveLockStats({required this.position, required this.value, required this.building, required this.buildingReturn, required this.readyPeriods, required this.ready});

  /// Its place in the lock tree, and its unit.
  final int position;
  final BigInt value;

  /// Is it held for the whole of the period that runs, and that period's return for it (null
  /// when not, or while no period runs).
  final bool building;
  final BigInt? buildingReturn;

  /// The ended periods it has not claimed, and their locked return (null when a return of one of
  /// them is not known; it always is once its epoch has begun).
  final int readyPeriods;
  final BigInt? ready;
}

/// The figures of the wallet's locks after the block at [height].
class QrReserveStats {
  const QrReserveStats({
    required this.height,
    required this.count,
    required this.locked,
    required this.epoch,
    required this.waiting,
    required this.period,
    required this.periodEndsIn,
    required this.epochEndsIn,
    required this.building,
    required this.buildingLocks,
    required this.ready,
    required this.readyClaims,
    required this.lastBlockMs,
    required this.locks,
  });

  final int height;

  /// The live locks, and what they hold.
  final int count;
  final BigInt locked;

  /// The Reserve epoch the next block is in, or the one that waits for its first lock deposit.
  final int epoch;
  final bool waiting;

  /// The period that runs (1 to 16), and the blocks left of it and of the epoch, the next block
  /// counted; null while the epoch waits (no period runs).
  final int? period;
  final int? periodEndsIn;
  final int? epochEndsIn;

  /// The locked return of the period that runs, for the locks held for all of it, and how many
  /// they are; null while no period runs.
  final BigInt? building;
  final int buildingLocks;

  /// The locked return of ended periods not claimed yet, and the stake claims that claim it
  /// (one a period a lock); null when a part of it is not known.
  final BigInt? ready;
  final int readyClaims;

  /// The time of the last block read, or null when the wallet does not hold it.
  final BigInt? lastBlockMs;
  final List<QrReserveLockStats> locks;
}

/// The figures of the locks in `book` after its last block (`book.height`). `lastBlockMs`: that
/// block's time, as the wallet holds it.
QrReserveStats qrReserveStats(QrLockBook book, {BigInt? lastBlockMs}) {
  final net = book.net;
  final height = book.height;
  final e = book.epoch;
  final live = book.live;
  int? period, periodEndsIn, epochEndsIn, running;
  if (!e.waiting) {
    final start = e.start!;
    // The periods of this epoch that have ended before the next block (lastEndedPeriod), so the
    // one the next block is in.
    final idx = (height - start) ~/ net.periodBlocks;
    period = idx + 1;
    running = e.epoch * qrReservePeriods + idx;
    periodEndsIn = start + (idx + 1) * net.periodBlocks - height;
    epochEndsIn = start + net.epochBlocks - height;
  }
  var locked = BigInt.zero;
  BigInt? building = running == null ? null : BigInt.zero;
  BigInt? ready = BigInt.zero;
  var buildingLocks = 0, readyClaims = 0;
  final rows = <QrReserveLockStats>[];
  for (final l in live) {
    locked += l.value;
    // Ended periods not claimed: from the lock's next period, epoch by epoch. A claim names a
    // period of the epoch of the lock's own next period; once every period of that epoch is
    // claimed, the lock's next period is the first of the next epoch.
    var p = l.next;
    var periods = 0;
    BigInt? sum = BigInt.zero;
    while (true) {
      final ep = p ~/ qrReservePeriods;
      final ended = book.lastEndedPeriod(ep);
      if (ended == null || ended < p) break;
      final k = ended - p + 1;
      final bps = book.rateBps(ep);
      periods += k;
      sum = bps == null || sum == null ? null : sum + qrPeriodReturn(l.value, bps) * BigInt.from(k);
      if (ended % qrReservePeriods != qrReservePeriods - 1) break;
      p = ended + 1;
    }
    readyClaims += periods;
    ready = ready == null || sum == null ? null : ready + sum;
    // Held for the whole of the period that runs: its next period is that one or an earlier one.
    final holds = running != null && l.next <= running;
    BigInt? due;
    if (holds) {
      final bps = book.rateBps(e.epoch);
      due = bps == null ? null : qrPeriodReturn(l.value, bps);
      buildingLocks += 1;
      building = building == null || due == null ? null : building + due;
    }
    rows.add(QrReserveLockStats(position: l.position, value: l.value, building: holds, buildingReturn: due, readyPeriods: periods, ready: sum));
  }
  return QrReserveStats(
    height: height,
    count: live.length,
    locked: locked,
    epoch: e.epoch,
    waiting: e.waiting,
    period: period,
    periodEndsIn: periodEndsIn,
    epochEndsIn: epochEndsIn,
    building: building,
    buildingLocks: buildingLocks,
    ready: ready,
    readyClaims: readyClaims,
    lastBlockMs: lastBlockMs,
    locks: List.unmodifiable(rows),
  );
}

/// About how long until `blocks` more blocks have come, at the chain's target time, from the
/// last block's time to `nowMs`; never below none.
int qrReserveAboutMs(int blocks, BigInt lastBlockMs, BigInt nowMs) {
  final left = lastBlockMs + BigInt.from(blocks) * BigInt.from(qrTargetBlockMs) - nowMs;
  return left.isNegative ? 0 : left.toInt();
}

String _two(int n) => n.toString().padLeft(2, '0');

/// A time left, in whole seconds, marked as about.
String qrAboutText(int ms) {
  final all = ms < 0 ? 0 : ms ~/ 1000;
  final d = all ~/ 86400, h = all % 86400 ~/ 3600, m = all % 3600 ~/ 60, s = all % 60;
  if (d > 0) return 'about $d d ${_two(h)} h ${_two(m)} min ${_two(s)} s';
  if (h > 0) return 'about $h h ${_two(m)} min ${_two(s)} s';
  if (m > 0) return 'about $m min ${_two(s)} s';
  return 'about $s s';
}
