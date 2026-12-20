// Vortex on the new chain (order C-1141): lock, vote, stake claim and withdraw from the open
// wallet. Each control has the wallet build the transaction, prove it on this device and hand it
// to the node it follows (QrWalletController.lock and .reserve), and the line under it says what
// became of it in plain words. Every figure here is the chain's: a lock shows once the chain
// holds it, and what a control offers is worked out from the wallet's own lock book (C-519).
//
// One transaction acts on one lock. So a stake claim, a vote or a withdrawal for several locks
// is several transactions, proved one after another. A vote mints nothing, so each vote carries
// in one coin of the wallet to pay its levy. A lock of 5.17 SHE has two ballot tags, so it casts
// two votes: one press of Vote takes both, and the wallet casts the second by itself, in an order
// and after a wait it draws (QrWalletController.vote).
import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';

import '../shear_units.dart';
import 'qr_lock_book.dart';
import 'qr_reserve.dart';
import 'qr_send_panel.dart' show kQrSendLevy;
import 'qr_suite.dart';
import 'qr_wallet_controller.dart';

const kQrVortexNotKnown = 'Not known until the wallet is at the tip.';
const kQrVortexNoLock = 'This wallet holds no lock.';
const kQrVortexProving = 'Building the proof on this device. Each transaction takes about fifteen seconds.';
const kQrVortexNoProver = 'This build has no prover for this device.';
const kQrVortexProofFailed = 'The proof could not be built on this device. Nothing was sent.';
const kQrVortexNodeTakesNone = 'The node this wallet follows does not take transactions yet. Nothing was sent.';
const kQrVortexNodeWait = 'The node asks you to wait a few seconds. Try again then.';
const kQrVortexClock = 'The Reserve clock moves at the next block. Try again after it.';
const kQrVortexNotAtTip = 'The wallet is still reading the chain. Try again when it says CONNECTED.';
const kQrVortexNoAnswer = 'The node did not answer in time. Check your figures before you try again.';
const kQrLockDone = 'Locked. The node has it. Your locks show here when the chain holds them.';
const kQrLockNoFunds = 'Spendable does not cover these locks and the levy.';
const kQrLockManyCoins = 'These locks would take more than two of your coins. Lock fewer at a time.';
const kQrLockTooMany = 'One transaction holds at most 16 locks.';
const kQrClaimNoneReady = 'No lock of this wallet has a stake claim ready.';
const kQrWithdrawLocked = 'Locks unlock when their epoch ends.';

/// A withdrawal ends a lock; what it has not claimed of ended periods would be given up.
const String kQrWithdrawClaimFirst =
    'Make the stake claims first. A withdrawal ends a lock, and the locked return of an ended period that was not claimed is given up.';
const kQrVoteWaiting = 'No vote is taken until the next epoch starts with its first lock.';
const kQrVoteNone = 'No lock of this wallet can vote now.';
const kQrVoteNoCoin = 'A vote carries in a coin to pay its levy, and none is Spendable.';
const kQrVortexLanding = 'Spendable grows when the chain shows them and an anchor holds them.';

String qrLockAmountLine(int tier) => tier == 1
    ? 'Amount: 5.17\u03c3 SHE a lock. Each lock is 2 votes, cast by two hidden ballot tags.'
    : 'Amount: 3.14159265358 SHE a lock (one π). Each lock is 1 vote.';

String qrLockTotalLine(int tier, int count) {
  if (count <= 0) return 'Enter how many locks.';
  if (count > qrLockSlotCount) return kQrLockTooMany;
  final total = qrLockUnits[tier] * BigInt.from(count);
  final votes = qrLockVotes[tier] * count;
  return 'Total: ${sheText(total)} SHE in $count ${count == 1 ? 'lock' : 'locks'}, $votes ${votes == 1 ? 'vote' : 'votes'}.';
}

/// The line a control shows for a refusal (a QrError reason).
String qrVortexFaultLine(String reason) {
  switch (reason) {
    case 'qr_lock_funds':
      return kQrLockNoFunds;
    case 'qr_lock_many_notes':
      return kQrLockManyCoins;
    case 'qr_lock_count':
      return kQrLockTooMany;
    case 'qr_prover_missing':
      return kQrVortexNoProver;
    case 'qr_reserve_no_coin':
      return kQrVoteNoCoin;
    case 'qr_reserve_claim_first':
      return kQrWithdrawClaimFirst;
    case 'qr_send_no_node':
    case 'qr_wallet_closed':
    case 'qr_wallet_answer':
      return kQrVortexNodeTakesNone;
  }
  if (reason.startsWith('qr_prover_')) return kQrVortexProofFailed;
  if (reason.endsWith('_not_at_tip') || reason.endsWith('_no_anchor')) return kQrVortexNotAtTip;
  final cut = reason.indexOf('_refused:');
  if (cut > 0) {
    final said = reason.substring(cut + '_refused:'.length);
    if (said == 'wallet_submit_off') return kQrVortexNodeTakesNone;
    if (said == 'wallet_submit_rate') return kQrVortexNodeWait;
    if (said == 'reserve_clock') return kQrVortexClock;
    return 'The node refused it ($said).';
  }
  return 'It could not be built ($reason). Nothing was sent.';
}

String _count(int n, String one, String many) => '$n ${n == 1 ? one : many}';

const kQrVoteBallotClosed = 'The ballot closed before a vote this wallet was to cast by itself could go. That vote was not cast.';

/// Why a vote the wallet was to cast by itself was given up, in plain words.
String qrVoteFaultLine(String reason) =>
    reason == 'qr_vote_ballot_closed' ? kQrVoteBallotClosed : 'A vote this wallet was to cast by itself was given up. ${qrVortexFaultLine(reason)}';

/// The warning for a ballot with `left` blocks to go, when a second vote is still to follow
/// (`second`); null when there is nothing to warn of.
String? qrVoteClosingLine(int? left, bool second) {
  if (!second || left == null || left >= qrVoteFollowBlocks) return null;
  return 'Voting on this ballot stops in ${_count(left, 'block', 'blocks')}. A 5.17σ lock casts its second vote '
      'up to $qrVoteFollowBlocks blocks after its first. A second vote that has not gone by then is not cast.';
}

/// The votes the wallet casts by itself, in plain words.
String qrVoteFollowLine(int queued) => queued == 1
    ? '1 more follows by itself while the wallet is open: it waits for a coin to pay its levy, or for the chain to hold the vote before it. A wallet closed before then casts it when it is opened again.'
    : '$queued more follow by themselves while the wallet is open: each waits for a coin to pay its levy, or for the chain to hold the vote before it. A wallet closed before then casts them when it is opened again.';

/// What became of one press of Vote: the votes handed in now, those that follow, and a fault.
String qrVoteSentLine(int sent, int queued, String? fault) {
  final done = 'Sent ${_count(sent, 'vote', 'votes')}.';
  if (fault != null) return sent == 0 ? fault : '$done $fault';
  if (queued == 0) return '$done $kQrVortexLanding';
  return sent == 0 ? 'No vote could be sent yet. ${qrVoteFollowLine(queued)}' : '$done ${qrVoteFollowLine(queued)}';
}

/// What the wallet's locks can do in the next block: those with a stake claim ready, those that
/// can be withdrawn (unlocked, with no ended period left to claim; `claimFirst` counts the
/// unlocked ones that must claim first), and the votes left to cast for `choice` (1 up, 2 hold, 3 down), each with
/// how many of its ballot tags that takes (`queued`: the votes the wallet is to cast by itself). Only locks an anchor holds and no action of which is on its way.
({List<QrOwnLock> claims, List<QrOwnLock> withdrawals, int claimFirst, List<({QrOwnLock lock, int tags})> votes, int queued, bool voteOpen, int live}) qrVortexReady(
    QrWalletController c, int choice) {
  final book = c.sync.ledger.locks;
  final anchor = book.anchor;
  final usable = [
    for (final l in c.locksFree)
      if (anchor != null && l.position < anchor.size) l,
  ];
  final claims = <QrOwnLock>[];
  final withdrawals = <QrOwnLock>[];
  var claimFirst = 0;
  final votes = <({QrOwnLock lock, int tags})>[];
  final ve = book.voteEpoch;
  for (final l in usable) {
    final due = book.claimDue(l);
    if (due) claims.add(l);
    // A withdrawal ends the lock and gives up what it has not claimed: claim first.
    if (l.unlock <= book.nextEpoch) {
      if (due) {
        claimFirst += 1;
      } else {
        withdrawals.add(l);
      }
    }
    if (ve != null) {
      final cast = l.ballot == ve + 1 ? l.cast : const [0, 0];
      // The ballot tags of the lock not cast this way yet: a vote each. Those the wallet is
      // already to cast by itself are not asked for again.
      final tags = (cast[0] != choice ? 1 : 0) + (l.value == qrLockUnits[1] && cast[1] != choice ? 1 : 0);
      if (tags > 0 && !c.voteQueued(l)) votes.add((lock: l, tags: tags));
    }
  }
  return (claims: claims, withdrawals: withdrawals, claimFirst: claimFirst, votes: votes, queued: c.votesQueued, voteOpen: ve != null, live: book.live.length);
}

class QrVortexPanel extends StatefulWidget {
  const QrVortexPanel({super.key, required this.controller, required this.book, required this.prove});

  /// The open wallet, or null while there is none: the form is shown and nothing can be sent.
  final QrWalletController? controller;

  /// The network the transactions are for.
  final Uint8List book;

  /// The prover: its input file in, the proof out.
  final Future<Uint8List> Function(Map<String, Object?> inputs) prove;

  @override
  State<QrVortexPanel> createState() => _QrVortexPanelState();
}

class _QrVortexPanelState extends State<QrVortexPanel> {
  final _countCtrl = TextEditingController(text: '1');
  int _tier = 0;
  int _choice = 2;
  bool _busy = false;
  String? _lockLine, _claimLine, _voteLine, _withdrawLine;

  @override
  void initState() {
    super.initState();
    widget.controller?.addListener(_changed);
  }

  @override
  void didUpdateWidget(QrVortexPanel old) {
    super.didUpdateWidget(old);
    if (old.controller != widget.controller) {
      old.controller?.removeListener(_changed);
      widget.controller?.addListener(_changed);
    }
  }

  @override
  void dispose() {
    widget.controller?.removeListener(_changed);
    _countCtrl.dispose();
    super.dispose();
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  int get _locks => int.tryParse(_countCtrl.text.trim()) ?? 0;

  String _faultOf(Object e) {
    if (e is QrError) return qrVortexFaultLine(e.reason);
    if (e is TimeoutException) return kQrVortexNoAnswer;
    return qrVortexFaultLine('unknown');
  }

  void _fillMax() {
    final spendable = widget.controller?.spendable;
    if (spendable == null) {
      setState(() => _lockLine = kQrVortexNotKnown);
      return;
    }
    final room = spendable - kQrSendLevy;
    final most = room.isNegative ? BigInt.zero : room ~/ qrLockUnits[_tier];
    setState(() => _countCtrl.text = '${most > BigInt.from(qrLockSlotCount) ? qrLockSlotCount : most.toInt()}');
  }

  Future<void> _lock() async {
    final c = widget.controller;
    if (c == null || _busy) return;
    setState(() {
      _busy = true;
      _lockLine = kQrVortexProving;
    });
    String line;
    try {
      await c.lock(locks: _locks, unit: _tier, fee: kQrSendLevy, book: widget.book, prove: widget.prove);
      line = kQrLockDone;
    } catch (e) {
      line = _faultOf(e);
    }
    if (!mounted) return;
    setState(() {
      _busy = false;
      _lockLine = line;
    });
  }

  /// One transaction a lock, one after another; stops at the first that is not taken.
  Future<void> _each<T>(List<T> todo, Future<void> Function(T) act, void Function(String) say, String one, String many,
      {String Function(int sent, int left)? noCoin}) async {
    if (_busy || todo.isEmpty) return;
    setState(() {
      _busy = true;
      say(kQrVortexProving);
    });
    var sent = 0;
    String? fault;
    for (final t in todo) {
      try {
        await act(t);
        sent += 1;
      } catch (e) {
        fault = e is QrError && e.reason == 'qr_reserve_no_coin' && noCoin != null ? noCoin(sent, todo.length - sent) : _faultOf(e);
        break;
      }
    }
    if (!mounted) return;
    final done = 'Sent ${_count(sent, one, many)}.';
    setState(() {
      _busy = false;
      say(fault == null ? '$done $kQrVortexLanding' : (sent == 0 ? fault : '$done $fault'));
    });
  }

  /// One press: every vote of every lock is asked of the wallet. It sends those that can go
  /// now, one transaction each, and casts the rest by itself.
  Future<void> _vote(List<({QrOwnLock lock, int tags})> todo) async {
    final c = widget.controller;
    if (c == null || _busy || todo.isEmpty) return;
    setState(() {
      _busy = true;
      _voteLine = kQrVortexProving;
    });
    var sent = 0;
    String? fault;
    for (final t in todo) {
      try {
        sent += await c.vote(lock: t.lock.position, choice: const ['', 'up', 'hold', 'down'][_choice], fee: kQrSendLevy, book: widget.book, prove: widget.prove);
      } catch (e) {
        fault = _faultOf(e);
        break;
      }
    }
    if (!mounted) return;
    setState(() {
      _busy = false;
      _voteLine = qrVoteSentLine(sent, c.votesQueued, fault);
    });
  }

  @override
  Widget build(BuildContext context) {
    final c = widget.controller;
    final atTip = c != null && c.phase == QrWalletPhase.atTip;
    final ready = atTip ? qrVortexReady(c, _choice) : null;
    final locked = atTip ? c.locked : null;
    final count = _locks;
    // A second vote still to follow, of a lock about to vote or of one that has: is there room?
    final closing = c == null || ready == null
        ? null
        : qrVoteClosingLine(c.sync.ledger.locks.voteBlocksLeft, ready.queued > 0 || ready.votes.any((v) => v.tags == 2));

    String claimLine() {
      if (ready == null) return kQrVortexNotKnown;
      if (ready.live == 0) return kQrVortexNoLock;
      if (ready.claims.isEmpty) return kQrClaimNoneReady;
      return ready.claims.length == 1 ? '1 stake claim is ready.' : '${ready.claims.length} stake claims are ready.';
    }

    String voteLine() {
      if (ready == null) return kQrVortexNotKnown;
      if (ready.live == 0) return kQrVortexNoLock;
      if (!ready.voteOpen) return kQrVoteWaiting;
      final n = ready.votes.fold<int>(0, (sum, v) => sum + v.tags);
      if (n == 0) return ready.queued == 0 ? kQrVoteNone : qrVoteFollowLine(ready.queued);
      final can = n == 1 ? '1 vote can be cast.' : '$n votes can be cast.';
      return ready.queued == 0 ? can : '$can ${qrVoteFollowLine(ready.queued)}';
    }

    String withdrawLine() {
      if (ready == null) return kQrVortexNotKnown;
      if (ready.live == 0) return kQrVortexNoLock;
      if (ready.withdrawals.isEmpty) return ready.claimFirst > 0 ? kQrWithdrawClaimFirst : kQrWithdrawLocked;
      final can = ready.withdrawals.length == 1 ? '1 lock can be withdrawn.' : '${ready.withdrawals.length} locks can be withdrawn.';
      if (ready.claimFirst == 0) return can;
      return '$can ${ready.claimFirst} more ${ready.claimFirst == 1 ? 'has' : 'have'} a stake claim to make first.';
    }

    Future<void> act(String mode, QrOwnLock l, {String? choice, bool second = false}) async {
      await c!.reserve(mode: mode, lock: l.position, choice: choice, second: second, fee: kQrSendLevy, book: widget.book, prove: widget.prove);
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          locked == null ? 'Locked: $kQrVortexNotKnown' : 'Locked: ${sheText(locked)} SHE in ${_count(ready!.live, 'lock', 'locks')}',
          key: const Key('reserve-locked'),
          style: const TextStyle(fontWeight: FontWeight.w600),
        ),
        const SizedBox(height: 12),
        DropdownButtonFormField<int>(
          key: const Key('reserve-lock-tier'),
          value: _tier,
          isExpanded: true,
          decoration: const InputDecoration(labelText: 'Lock size'),
          items: const [
            DropdownMenuItem(value: 0, child: Text('π lock: 3.14159265358 SHE, 1 vote')),
            DropdownMenuItem(value: 1, child: Text('5.17σ lock: 5.17 SHE, 2 votes')),
          ],
          onChanged: (v) => setState(() => _tier = v ?? 0),
        ),
        const SizedBox(height: 12),
        Text(qrLockAmountLine(_tier), key: const Key('reserve-amount'), style: const TextStyle(fontWeight: FontWeight.w600)),
        const SizedBox(height: 16),
        TextField(
          key: const Key('reserve-lock-sets'),
          controller: _countCtrl,
          keyboardType: TextInputType.number,
          decoration: const InputDecoration(labelText: 'How many locks'),
          onChanged: (_) => setState(() {}),
        ),
        const SizedBox(height: 8),
        Text(qrLockTotalLine(_tier, count), key: const Key('reserve-lock-total')),
        Wrap(
          spacing: 8,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            FilledButton(
              key: const Key('reserve-lock'),
              onPressed: atTip && !_busy && count >= 1 && count <= qrLockSlotCount ? () => unawaited(_lock()) : null,
              child: const Text('Lock'),
            ),
            TextButton(key: const Key('reserve-lock-max'), onPressed: _fillMax, child: const Text('Max')),
          ],
        ),
        if (_lockLine != null) Text(_lockLine!, key: const Key('reserve-lock-status')),
        const SizedBox(height: 20),
        const Text('Stake claim', style: TextStyle(fontWeight: FontWeight.w600)),
        const Text('Claims the locked return of one ended period for each lock that has one.'),
        FilledButton(
          key: const Key('reserve-claim'),
          onPressed: ready != null && !_busy && ready.claims.isNotEmpty
              ? () => unawaited(_each(ready.claims, (l) => act('claim', l), (s) => _claimLine = s, 'stake claim', 'stake claims'))
              : null,
          child: const Text('Stake claim'),
        ),
        Text(_claimLine ?? claimLine(), key: const Key('reserve-claim-status')),
        const SizedBox(height: 20),
        const Text('Vote', style: TextStyle(fontWeight: FontWeight.w600)),
        DropdownButtonFormField<int>(
          key: const Key('reserve-vote-choice'),
          value: _choice,
          isExpanded: true,
          decoration: const InputDecoration(labelText: 'Your vote'),
          items: const [
            DropdownMenuItem(value: 1, child: Text('Up')),
            DropdownMenuItem(value: 2, child: Text('Hold')),
            DropdownMenuItem(value: 3, child: Text('Down')),
          ],
          onChanged: (v) => setState(() {
            _choice = v ?? 2;
            _voteLine = null;
          }),
        ),
        const SizedBox(height: 8),
        FilledButton(
          key: const Key('reserve-vote-submit'),
          onPressed: ready != null && !_busy && ready.votes.isNotEmpty
              ? () => unawaited(_vote(ready.votes))
              : null,
          child: const Text('Vote'),
        ),
        Text(_voteLine ?? voteLine(), key: const Key('reserve-vote-status')),
        if (closing != null) Text(closing, key: const Key('reserve-vote-closing')),
        if (c != null && atTip && c.voteFault != null) Text(qrVoteFaultLine(c.voteFault!), key: const Key('reserve-vote-fault')),
        const SizedBox(height: 20),
        const Text('Withdraw', style: TextStyle(fontWeight: FontWeight.w600)),
        FilledButton(
          key: const Key('reserve-withdraw'),
          onPressed: ready != null && !_busy && ready.withdrawals.isNotEmpty
              ? () => unawaited(_each(ready.withdrawals, (l) => act('withdraw', l), (s) => _withdrawLine = s, 'withdrawal', 'withdrawals'))
              : null,
          child: const Text('Withdraw'),
        ),
        Text(_withdrawLine ?? withdrawLine(), key: const Key('reserve-withdraw-status')),
      ],
    );
  }
}
