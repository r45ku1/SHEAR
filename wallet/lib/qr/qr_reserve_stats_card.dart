// The live figures of the wallet's locks on Vortex -> The Reserve (Owner order C-1271), beside
// the lock, stake claim, vote and withdraw controls (qr_vortex_panel.dart), which it leaves as
// they are. The figures are the chain's as the wallet has read it (qr_reserve_stats.dart): they
// move when a block is read or the wallet goes over to another branch, and nowhere else. Between
// blocks only the time left moves: once a second the card writes it again from the last block's
// time and the chain's target block time, marked as about. That is all the clock does; the
// figures are worked out once a block. Every SHE figure is drawn as SheText (C-590: the last two
// decimals small), as every other SHE figure of the screen.
import 'dart:async';

import 'package:flutter/material.dart';

import '../she_figure.dart';
import '../shear_units.dart';
import 'qr_reserve_stats.dart';
import 'qr_wallet_controller.dart';

const kQrStatsTitle = 'Your locks';
const kQrStatsNotKnown = 'Not known until the wallet is at the tip.';
const kQrStatsReading = 'The wallet is still reading the chain.';
const kQrStatsNoNode = 'No node answers.';
const kQrStatsNoLock = 'This wallet holds no lock.';
const kQrStatsNoPeriod = 'none. No period runs until the next epoch starts with its first lock.';
const kQrStatsFrom = 'Figures from the chain as this wallet has read it. Times are about, from the last block.';

String _n(int n, String one, String many) => '$n ${n == 1 ? one : many}';

/// The line under the return building this period.
String qrStatsBuildingNote(int building, int count) {
  final from = 'From ${_n(building, 'lock', 'locks')} held for all of this period. It is ready to claim when the period ends, for each lock still held then.';
  if (building == count) return from;
  final rest = count - building;
  return '$from The other ${_n(rest, 'lock starts', 'locks start')} with a later period.';
}

class QrReserveStatsCard extends StatefulWidget {
  const QrReserveStatsCard({super.key, required this.controller});

  /// The open wallet, or null while there is none.
  final QrWalletController? controller;

  @override
  State<QrReserveStatsCard> createState() => _QrReserveStatsCardState();
}

class _QrReserveStatsCardState extends State<QrReserveStatsCard> {
  Timer? _tick;
  QrReserveStats? _stats;
  (int, int)? _at;

  @override
  void initState() {
    super.initState();
    widget.controller?.addListener(_changed);
  }

  @override
  void didUpdateWidget(QrReserveStatsCard old) {
    super.didUpdateWidget(old);
    if (old.controller != widget.controller) {
      old.controller?.removeListener(_changed);
      widget.controller?.addListener(_changed);
      _at = null;
    }
  }

  @override
  void dispose() {
    widget.controller?.removeListener(_changed);
    _tick?.cancel();
    _tick = null;
    super.dispose();
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  /// The figures at the wallet's tip, worked out again only when the ledger has moved (a block
  /// read, or a state gone back to); null while the wallet is not at the tip.
  QrReserveStats? _figures(QrWalletController? c) {
    if (c == null || c.phase != QrWalletPhase.atTip) {
      _at = null;
      return _stats = null;
    }
    final ledger = c.sync.ledger;
    final at = (ledger.revision, ledger.height);
    if (_at != at || _stats == null) {
      _at = at;
      _stats = qrReserveStats(ledger.locks, lastBlockMs: c.sync.timeMsAt(ledger.height));
    }
    return _stats;
  }

  // The clock runs only while there is a time left to show.
  void _clock(bool on) {
    if (!on) {
      _tick?.cancel();
      _tick = null;
      return;
    }
    _tick ??= Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted) setState(() {});
    });
  }

  @override
  Widget build(BuildContext context) {
    final c = widget.controller;
    final s = _figures(c);
    const title = Text(kQrStatsTitle, style: TextStyle(fontWeight: FontWeight.w600));
    if (s == null) {
      _clock(false);
      final why = c == null
          ? kQrStatsNotKnown
          : (c.phase == QrWalletPhase.noNode ? '$kQrStatsNoNode $kQrStatsNotKnown' : '$kQrStatsReading $kQrStatsNotKnown');
      return Column(
        key: const Key('reserve-stats'),
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          title,
          Text(why, key: const Key('reserve-stats-status')),
          const Text('Locks: $kSheUnknown', key: Key('reserve-stats-count')),
          const SheText('Locked: $kSheUnknown', key: Key('reserve-stats-locked')),
          const SheText('Return building this period: $kSheUnknown', key: Key('reserve-stats-building')),
          const SheText('Return ready to claim: $kSheUnknown', key: Key('reserve-stats-ready')),
          const Text('Period ends in: $kSheUnknown', key: Key('reserve-stats-ends')),
        ],
      );
    }
    if (s.count == 0) {
      _clock(false);
      return const Column(
        key: Key('reserve-stats'),
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [title, Text(kQrStatsNoLock, key: Key('reserve-stats-status'))],
      );
    }
    final last = s.lastBlockMs;
    _clock(!s.waiting && last != null);
    final now = c!.sync.nowMs();
    String left(int blocks) {
      final b = _n(blocks, 'block', 'blocks');
      return last == null ? b : '$b, ${qrAboutText(qrReserveAboutMs(blocks, last, now))}';
    }

    final building = s.waiting
        ? 'Return building this period: $kQrStatsNoPeriod'
        : 'Return building this period: ${s.building == null ? kSheUnknown : '${sheText(s.building!)} SHE'}';
    final ready = s.ready == null
        ? 'Return ready to claim: $kSheUnknown'
        : (s.readyClaims == 0
            ? 'Return ready to claim: ${sheText(s.ready!)} SHE'
            : 'Return ready to claim: ${sheText(s.ready!)} SHE in ${_n(s.readyClaims, 'stake claim', 'stake claims')}');
    return Column(
      key: const Key('reserve-stats'),
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        title,
        Text('Locks: ${s.count}', key: const Key('reserve-stats-count')),
        SheText('Locked: ${sheText(s.locked)} SHE', key: const Key('reserve-stats-locked')),
        SheText(building, key: const Key('reserve-stats-building')),
        if (!s.waiting) Text(qrStatsBuildingNote(s.buildingLocks, s.count), key: const Key('reserve-stats-building-note')),
        SheText(ready, key: const Key('reserve-stats-ready')),
        Text(s.waiting ? 'Period ends in: no period runs now.' : 'Period ends in: ${left(s.periodEndsIn!)}', key: const Key('reserve-stats-ends')),
        Text(s.waiting ? 'Epoch ends in: this epoch has ended. The next starts with the first lock made.' : 'Epoch ends in: ${left(s.epochEndsIn!)}',
            key: const Key('reserve-stats-epoch-ends')),
        const Text(kQrStatsFrom, key: Key('reserve-stats-from')),
      ],
    );
  }
}
