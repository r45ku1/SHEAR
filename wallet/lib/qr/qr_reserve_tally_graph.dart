// The ballot as it stands, on Vortex -> The Reserve (Owner order C-1270): one bar for each
// choice, up, hold and down, with the votes the chain counts on it so far, moving as blocks with
// votes land. It is the bar graph the earlier wallet showed at the top of its Reserve screen
// (shear_reserve_towers.dart), in the same card, now fed by the new chain: each figure is a
// count of the votes in the blocks this wallet has read (qr_ballot_tally.dart), each ballot tag
// once with its last vote. No figure is shown until the wallet has read the ballot from its
// start to the tip (C-519); a count not known is a dash, never 0.
import 'package:flutter/material.dart';

import '../shear_units.dart' show kSheUnknown;
import 'qr_ballot_tally.dart';
import 'qr_wallet_controller.dart';

const kQrTallyEmpty = 'No votes yet on this ballot.';
const kQrTallyReading = 'The wallet is still reading the chain. The counts show when it is at the tip.';
const kQrTallyNotRead = 'This wallet did not read this ballot from its start, so its counts are not shown. They show from the next ballot.';

/// Under the bars, once the counts are known.
String qrTallyStatusLine(int height) => 'As the chain holds it at block $height. Each ballot tag counts once, with its last vote.';

/// How many votes are cast, of the most the ballot can count when that is known.
String qrTallyCastLine(int? cast, int? live) {
  if (cast == null) return 'Votes cast: $kSheUnknown';
  if (live == null) return '$cast ${cast == 1 ? 'vote' : 'votes'} cast';
  return '$cast of $live ${live == 1 ? 'vote' : 'votes'} cast';
}

/// The graph of one ballot. `view` null: no open wallet. `atTip`: whether the wallet has read
/// the chain to the node's tip.
class QrReserveTallyGraph extends StatelessWidget {
  const QrReserveTallyGraph({super.key, required this.view, required this.atTip});

  final QrBallotView? view;
  final bool atTip;

  // The card of the earlier Reserve screen's bar graph.
  static const _card = Color(0xFF12181E);
  static const _ink = Color(0xFFE7EEF4);
  static const _muted = Color(0xFF8AA0B4);
  static const _cyan = Color(0xFF3DDCFF);
  static const _stub = Color(0xFF3A4553);
  static const _fill = Color(0xFF1F8F78);
  static const _track = 72.0;
  static const _stubH = 14.0;
  static const _labels = ['Up', 'Hold', 'Down'];

  @override
  Widget build(BuildContext context) {
    final v = view;
    final counts = v != null && atTip && v.read ? v.counts : null;
    final cast = counts?.fold<int>(0, (s, n) => s + n);
    final most = counts == null ? 0 : counts.fold<int>(0, (m, n) => n > m ? n : m);
    final String? partial = v == null || !atTip ? kQrTallyReading : (counts == null ? kQrTallyNotRead : null);
    return Container(
      key: const Key('reserve-tally-graph'),
      width: double.infinity,
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 12),
      decoration: BoxDecoration(
        color: _card,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: const Color(0xFF243140)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              const Text(
                'VORTEX',
                style: TextStyle(color: _cyan, fontWeight: FontWeight.w700, letterSpacing: 0.6, fontSize: 13),
              ),
              const Spacer(),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(20),
                  border: Border.all(color: const Color(0xFF3A4A5C)),
                ),
                child: const Text(
                  'RESERVE',
                  style: TextStyle(color: _ink, fontSize: 12, fontWeight: FontWeight.w600, letterSpacing: 0.4),
                ),
              ),
            ],
          ),
          const SizedBox(height: 14),
          Text(
            'Ballot of epoch ${v == null ? kSheUnknown : v.epoch}',
            key: const Key('reserve-tally-epoch'),
            style: const TextStyle(color: _muted, fontSize: 13),
          ),
          Text(
            qrTallyCastLine(cast, counts == null ? null : v!.live),
            key: const Key('reserve-tally-cast'),
            style: const TextStyle(color: _ink, fontSize: 22, fontWeight: FontWeight.w700, height: 1.2),
          ),
          const SizedBox(height: 16),
          Row(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              for (var i = 0; i < qrBallotOptions.length; i++) Expanded(child: _bar(i, counts, cast, most)),
            ],
          ),
          const SizedBox(height: 8),
          // The two ends of the line, apart where they fit; on a narrow screen the second goes
          // under the first, so neither is cut.
          const Wrap(
            alignment: WrapAlignment.spaceBetween,
            spacing: 12,
            children: [
              Text('Ballot', style: TextStyle(color: _muted, fontSize: 13)),
              Text('Hash bonus ±1 rho', style: TextStyle(color: _muted, fontSize: 13)),
            ],
          ),
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: partial != null
                ? Text(partial, key: const Key('reserve-tally-partial'), style: const TextStyle(color: _muted, fontSize: 12))
                : cast == 0
                    ? const Text(kQrTallyEmpty, key: Key('reserve-tally-empty'), style: TextStyle(color: _muted, fontSize: 12))
                    : Text(qrTallyStatusLine(v!.height), key: const Key('reserve-tally-status'), style: const TextStyle(color: _muted, fontSize: 12)),
          ),
        ],
      ),
    );
  }

  Widget _bar(int i, List<int>? counts, int? cast, int most) {
    final option = qrBallotOptions[i];
    final n = counts?[i];
    // Not known: a dash. A ballot with no vote yet: no figure on any bar.
    final figure = n == null ? kSheUnknown : (cast == 0 ? '' : '$n');
    final share = n == null || most == 0 ? 0.0 : n / most;
    return Column(
      key: Key('reserve-tally-bar-$option'),
      children: [
        Text(
          figure,
          key: Key('reserve-tally-count-$option'),
          textAlign: TextAlign.center,
          style: const TextStyle(color: _ink, fontSize: 12, fontWeight: FontWeight.w600),
        ),
        const SizedBox(height: 4),
        SizedBox(
          height: _track,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8),
            child: Align(
              alignment: Alignment.bottomCenter,
              child: AnimatedContainer(
                key: Key('reserve-tally-fill-$option'),
                duration: const Duration(milliseconds: 240),
                height: _stubH + share * (_track - _stubH),
                width: double.infinity,
                decoration: BoxDecoration(
                  color: n != null && n > 0 ? _fill : _stub,
                  borderRadius: BorderRadius.circular(4),
                ),
              ),
            ),
          ),
        ),
        const SizedBox(height: 6),
        Text(_labels[i], textAlign: TextAlign.center, style: const TextStyle(color: _muted, fontSize: 12)),
      ],
    );
  }
}

/// The graph of the open wallet: the ballot a vote in the next block counts on, as its lock
/// book has counted it, drawn again whenever the wallet reads a block or its link changes.
class QrReserveTally extends StatefulWidget {
  const QrReserveTally({super.key, required this.controller});

  /// The open wallet, or null while there is none.
  final QrWalletController? controller;

  @override
  State<QrReserveTally> createState() => _QrReserveTallyState();
}

class _QrReserveTallyState extends State<QrReserveTally> {
  @override
  void initState() {
    super.initState();
    widget.controller?.addListener(_changed);
  }

  @override
  void didUpdateWidget(QrReserveTally old) {
    super.didUpdateWidget(old);
    if (old.controller != widget.controller) {
      old.controller?.removeListener(_changed);
      widget.controller?.addListener(_changed);
    }
  }

  @override
  void dispose() {
    widget.controller?.removeListener(_changed);
    super.dispose();
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final c = widget.controller;
    return QrReserveTallyGraph(view: c?.sync.ledger.locks.ballotView, atTip: c?.phase == QrWalletPhase.atTip);
  }
}
