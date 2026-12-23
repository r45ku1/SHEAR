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
// only its own key tells and after a wait it draws (QrWalletController.vote).
import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';

import '../shear_units.dart';
import 'qr_lock_book.dart';
import 'qr_reserve.dart';
import 'qr_reserve_build.dart' show qrReserveChoices;
import 'qr_coin_goal_line.dart';
import 'qr_hold.dart' show qrHandInKept, qrHandInRefused, qrMayHaveLanded;
import 'qr_send_panel.dart' show kQrSendLevy, kQrCoinsBusy, kQrNoNodeReached;
import 'qr_suite.dart';
import 'qr_wallet_controller.dart';
import 'qr_wallet_ledger.dart' show qrBlocksUntilHeld;

const kQrVortexNotKnown = 'Not known until the wallet is at the tip.';
const kQrVortexNoLock = 'This wallet holds no lock.';
const kQrVortexProving = 'Building the proof on this device. Each transaction takes about fifteen seconds.';
const kQrVortexNoProver = 'This build has no prover for this device.';
const kQrVortexProofFailed = 'The proof could not be built on this device. Nothing was sent.';
const kQrVortexLinkDropped = 'The link to the node dropped before it answered. It may still land: check History before you try again.';
const kQrVortexFileFault = 'The wallet file could not be written, so nothing was started. Nothing was sent.';
const kQrVortexNodeTakesNone = 'The node this wallet follows does not take transactions yet. Nothing was sent.';
const kQrVortexEarlierThere =
    'The node, or the chain, has an earlier transaction with this lock or this coin already. Wait until its block shows here before you try again.';
const kQrVortexNotAtTip = 'The wallet is still reading the chain. Try again when it says CONNECTED.';
const kQrVortexKept = 'No node has said yes to it. The wallet keeps it and looks after it by itself, also after it was closed: the line just above Stake claim says how it stands. Do not ask for it again.';
const kQrVortexRefused = 'A node refused it. It has left this wallet all the same and may still land, so what it spends is held: the line just above Stake claim says until when. Do not ask for it again before then.';
const kQrVortexNoAnswer = 'The node did not answer in time. It may still land: check History before you try again.';
const kQrLockDone = 'Locked. The node has it. Your locks show here when the chain holds them.';
const kQrLockNoFunds = 'Spendable does not cover these locks and the levy.';
const kQrLockManyCoins = 'Your coins are too small to make up these locks, even merged.';
const kQrLockMerging = 'Your coins are being merged for this lock. The wallet hands the lock in by itself once they are.';
const kQrLockTooMany = 'One transaction holds at most 16 locks.';

/// The chain moved on while the proof was built, and a lock handed in now would unlock an epoch
/// later than when Lock was pressed: it was not handed in.
const kQrLockTermsMoved =
    'Nothing was locked: while the proof was built the chain moved on, and a lock now would unlock in a later epoch than when you pressed Lock. Press Lock again to lock on the new terms.';
const kQrClaimNoneReady = 'No lock of this wallet has a stake claim ready.';
const kQrWithdrawLocked = 'Locks unlock when their epoch ends.';

/// A withdrawal ends a lock; what it has not claimed of ended periods would be given up.
const String kQrWithdrawClaimFirst =
    'Make the stake claims first. A withdrawal ends a lock, and the locked return of an ended period that was not claimed is given up.';
const kQrVoteWaiting = 'No vote is taken until the next epoch starts with its first lock.';
const kQrVoteNone = 'No lock of this wallet can vote now.';

/// The chain shows this choice, and an earlier vote of another one may still land over it.
const kQrVoteKeepPress =
    'The chain shows this choice, but an earlier vote of yours with another choice may still land. Press Vote to keep this one: if the other lands, the wallet casts yours again by itself, while it is open and this ballot takes votes.';

/// As [kQrVoteKeepPress], once Vote was pressed.
const kQrVoteKept =
    'The chain shows this choice. If your earlier vote with another choice still lands, the wallet casts your choice again by itself, while it is open and this ballot takes votes.';

/// As both, near the end of the ballot: when the earlier vote lands, no lock can vote again in time
/// ([qrVoteCanFollow]).
const kQrVoteKeepLate =
    'The chain shows this choice, but an earlier vote of yours with another choice may still land. If it does, the ballot shows its choice: it is too late in this ballot to cast yours again.';

/// What the votes a press asks for cost: one levy each, `votes` of them (QrWalletController.votesAsked counts
/// also the vote that shows a lock's ballot tag again before the other one goes). `keeps`: the press also
/// keeps a choice the chain shows, which costs a levy only if it has to be cast again. `spendable`: what
/// there is to pay it from, or null when not known. Null when nothing is to be paid.
String? qrVoteLevyLine(int votes, {bool keeps = false, BigInt? spendable}) {
  final kept = 'a vote cast again to keep your choice costs ${sheText(kQrSendLevy)} SHE more';
  if (votes == 0) return keeps ? 'Levy: nothing now; $kept.' : null;
  final all = kQrSendLevy * BigInt.from(votes);
  final short = spendable != null && spendable < all;
  return 'Levy: ${sheText(all)} SHE for ${_count(votes, 'vote', 'votes')}, from Spendable${keeps ? '; $kept' : ''}.'
      '${short ? ' Spendable does not cover it: what it does not cover waits for a coin.' : ''}';
}

/// A live lock that can vote once an anchor holds it, and no other can now (Owner order, 21 Dec
/// 2026): the exact blocks until it can, the 9 confirmations and the anchor every 8 blocks
/// together (qrBlocksUntilHeld). `locks` is how many wait for that same block.
String qrVoteAnchorLine(int blocks, {int locks = 1}) {
  final when = blocks <= 1 ? '1 block' : '$blocks blocks';
  return locks > 1
      ? 'Your locks can vote in $when (waiting for anchor confirmation).'
      : 'Your lock can vote in $when (waiting for anchor confirmation).';
}

/// The line for locks that can vote once an anchor holds them, `blocks` from the tip, while
/// votes are taken without a break for the next `closes` blocks (QrLockBook.voteBlocksLeft) and
/// the running epoch has `ends` blocks left (QrLockBook.epochBlocksLeft; as `closes` when not
/// given). A node takes a vote only while at least two of those blocks are left (a block holds
/// what its parent named), so:
/// - `blocks` <= `closes` - 2: the lock votes on the ballot open now ([qrVoteAnchorLine]);
/// - else, before the cutoff (`closes` < `ends`), when the next ballot is still taking votes
///   then: the lock votes on the next ballot, which opens at the cutoff without a break
///   ([qrVoteNextBallotLine]);
/// - else voting pauses at the epoch's end until a lock starts the next epoch; the ballot then
///   open goes on there ([qrVotePausesLine]).
String qrVoteWaitLine(int blocks, int? closes, {int locks = 1, int? ends}) {
  if (closes == null || blocks <= closes - 2) return qrVoteAnchorLine(blocks, locks: locks);
  final end = ends ?? closes;
  final next = blocks > closes ? blocks : closes;
  if (closes < end && next <= end - 2) return qrVoteNextBallotLine(next, locks: locks);
  return qrVotePausesLine(end, locks: locks);
}

/// As [qrVoteAnchorLine], when the ballot open now closes before the lock can vote and the next
/// one opens at once: the lock votes on that one, in `blocks` blocks.
String qrVoteNextBallotLine(int blocks, {int locks = 1}) {
  final when = blocks <= 1 ? '1 block' : '$blocks blocks';
  return locks > 1 ? 'Your locks can vote in $when, on the next ballot.' : 'Your lock can vote in $when, on the next ballot.';
}

/// When the epoch ends (`ends` blocks) before the lock can vote: no vote is taken from then
/// until a lock starts the next epoch, and no count of blocks is promised.
String qrVotePausesLine(int ends, {int locks = 1}) {
  final when = ends <= 1 ? '1 block' : '$ends blocks';
  return locks > 1
      ? 'Voting pauses when this epoch ends in $when. Your locks can vote once the next epoch starts with its first lock.'
      : 'Voting pauses when this epoch ends in $when. Your lock can vote once the next epoch starts with its first lock.';
}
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
  // What became of a lock the wallet made by itself, or of the merging for it: the goal's own
  // words.
  if (qrIsCoinFault(reason)) return qrCoinFaultLine(reason);
  switch (reason) {
    case 'qr_send_unreached':
      return kQrNoNodeReached;
    case 'qr_lock_funds':
      return kQrLockNoFunds;
    case 'qr_lock_many_notes':
      return kQrLockManyCoins;
    case 'qr_lock_merging':
      return kQrLockMerging;
    case 'qr_coins_busy':
      return kQrCoinsBusy;
    case 'qr_lock_terms_moved':
      return kQrLockTermsMoved;
    case 'qr_lock_count':
      return kQrLockTooMany;
    case 'qr_prover_missing':
      return kQrVortexNoProver;
    case 'qr_reserve_no_coin':
      return kQrVoteNoCoin;
    case 'qr_reserve_claim_first':
      return kQrWithdrawClaimFirst;
    case 'qr_send_no_node':
      return kQrVortexNodeTakesNone;
    // The link dropped under the hand-in: the node may hold it.
    case 'qr_wallet_closed':
    case 'qr_wallet_answer':
      return kQrVortexLinkDropped;
    case 'qr_wallet_file':
      return kQrVortexFileFault;
    case qrHandInKept:
      return kQrVortexKept;
    case qrHandInRefused:
      return kQrVortexRefused;
  }
  // Handed in, and no answer: never that nothing was sent.
  if (qrMayHaveLanded(QrError(reason))) return kQrVortexNoAnswer;
  if (reason.startsWith('qr_prover_')) return kQrVortexProofFailed;
  if (reason.endsWith('_not_at_tip') || reason.endsWith('_no_anchor')) return kQrVortexNotAtTip;
  final cut = reason.indexOf('_refused:');
  if (cut > 0) {
    final said = reason.substring(cut + '_refused:'.length);
    if (const {'mempool_conflict', 'stem_conflict', 'replace_named', 'lock_spent', 'double_spend'}.contains(said)) return kQrVortexEarlierThere;
    // An action made again: the one before it stands, and the two spend the same lock.
    return 'The node refused it ($said). It has left this wallet all the same: that one, or the one before it, may still land.';
  }
  return 'It could not be built ($reason). Nothing was sent.';
}

String _count(int n, String one, String many) => '$n ${n == 1 ? one : many}';

const kQrVoteBallotClosed = 'The ballot closed before a vote this wallet was to cast by itself could go. That vote was not cast.';

/// Why a vote the wallet was to cast by itself was given up, in plain words. `choice` is that of a vote it was
/// too late for (QrWalletController.voteLateChoice): the box may show another.
String qrVoteFaultLine(String reason, {String? choice}) => switch (reason) {
      'qr_vote_ballot_closed' => kQrVoteBallotClosed,
      'qr_vote_unanswered' => kQrVoteUnanswered,
      'qr_vote_dropped' => kQrVoteDropped,
      'qr_vote_too_late' => _voteTooLate(switch (choice) { 'up' => 'for Up', 'hold' => 'for Hold', 'down' => 'for Down', _ => 'with the choice you asked for' }),
      _ => 'A vote this wallet was to cast by itself was given up. ${qrVortexFaultLine(reason)}',
    };

/// The chain shows one vote of a lock with this choice, and the other can not follow in this ballot any more.
final kQrVoteTooLate = _voteTooLate('with this choice');

String _voteTooLate(String cast) =>
    'The chain shows one vote of your lock $cast. It is too late in this ballot for the other to follow, so that one is not cast in this ballot, and no levy is paid for it.';

/// A vote handed in with no answer whose later try failed on this device or was refused: the wallet
/// tries no more, and the first hand-in may still land. It goes once the chain holds the vote.
const kQrVoteUnanswered =
    'A vote was sent, but no node said yes to it, and the wallet does not send it again. It may still land. If it can still be cast here in a few blocks, press Vote again: it counts once.';

/// A vote given up together with one that got no answer: no node has it.
const kQrVoteDropped = 'A vote this wallet was to cast by itself was given up, and was not cast. Press Vote again to cast it while this ballot is open.';

/// The warning for a ballot with `left` blocks to go, when a second vote is still to follow
/// (`second`); null when there is nothing to warn of.
String? qrVoteClosingLine(int? left, bool second) {
  if (!second || left == null || left >= qrVoteFollowBlocks) return null;
  return 'Voting on this ballot stops in ${_count(left, 'block', 'blocks')}. A 5.17σ lock casts its second vote '
      'up to $qrVoteFollowBlocks blocks after its first. A second vote that has not gone by then is not cast.';
}

/// The votes the wallet casts by itself, in plain words.
String qrVoteFollowLine(int queued) => queued == 1
    ? '1 more follows by itself while the wallet is open: it waits for a coin to pay its levy, or for the chain to hold the vote before it. A wallet closed before then casts it when it is opened again in the same epoch.'
    : '$queued more follow by themselves while the wallet is open: each waits for a coin to pay its levy, or for the chain to hold the vote before it. A wallet closed before then casts them when it is opened again in the same epoch.';

/// The votes that were handed in and got no answer (QrWalletController.votesUnanswered). Each is
/// handed in again while the chain does not show it; the lock's leaf is spent by one of the two at
/// most, so it counts once.
String qrVoteUnansweredLine(int votes) => votes == 1
    ? '1 vote was sent, but the node did not answer. It may still land. While the chain does not show it, the wallet sends it again by itself; it counts once.'
    : '$votes votes were sent, but the node did not answer. They may still land. While the chain does not show them, the wallet sends them again by itself; each counts once.';

/// As [qrVoteUnansweredLine], of those no node has said yes to yet, though none left one without an answer
/// either (QrWalletController.votesUntaken).
String qrVoteUntakenLine(int votes) => votes == 1
    ? 'No node has said yes to 1 vote yet. It may still land. While the chain does not show it, the wallet looks after it by itself; it counts once.'
    : 'No node has said yes to $votes votes yet. They may still land. While the chain does not show them, the wallet looks after them by itself; each counts once.';

// The votes that may still land with no yes of a node's, `untaken` of them as [qrVoteUntakenLine] says.
List<String> _openVotes(int unanswered, int untaken) => [
      if (unanswered > untaken) qrVoteUnansweredLine(unanswered - untaken),
      if (untaken > 0) qrVoteUntakenLine(untaken),
    ];

/// The votes the wallet is to cast by itself: those handed in with no answer (`unanswered` of the
/// `queued`, `untaken` of them not taken by a node that did answer, or given to none yet), those that wait for an earlier vote the node has already (`behind`, qrVotesBehind), then
/// the others that wait.
String qrVoteQueuedLine(int queued, int unanswered, {({int votes, String line})? behind, int untaken = 0}) {
  final follow = queued - unanswered - (behind?.votes ?? 0);
  return [
    ..._openVotes(unanswered, untaken),
    if (behind != null) behind.line,
    if (follow > 0) qrVoteFollowLine(follow),
  ].join(' ');
}

/// `fault` without its word that nothing was sent: for a press after a transaction that went, or while an
/// earlier one of the same action may still land.
String qrNotSaidUnsent(String fault) => fault.replaceAll(' Nothing was sent.', '').replaceAll(', so nothing was sent.', '.');

/// Why a press of Vote stopped, for a press that did hand something in, or a lock whose earlier vote may
/// still land: `fault` without its word that nothing was sent, which holds for the last vote only. `left`: that
/// vote has left the wallet ([_hasLeft]), and is not said not to be sent.
String qrVoteRestLine(String fault, {required bool left}) => '${left ? '' : 'A vote of this press was not sent. '}${qrNotSaidUnsent(fault)}';

// Whether a hand-in that ended with `e` had left the wallet: with no answer, or with a node's refusal.
bool _hasLeft(Object e) => qrMayHaveLanded(e) || (e is QrError && e.reason.contains('_refused:'));

/// What became of one press of Vote: the votes handed in now, those handed in with no answer
/// (`unanswered` of the `queued`), those that follow, and a fault.
String qrVoteSentLine(int sent, int queued, String? fault, {int unanswered = 0, ({int votes, String line})? behind, int untaken = 0}) {
  final done = 'Sent ${_count(sent, 'vote', 'votes')}.';
  if (fault != null) {
    return [if (sent > 0) done, ..._openVotes(unanswered, untaken), fault].join(' ');
  }
  if (queued == 0) return '$done $kQrVortexLanding';
  final rest = qrVoteQueuedLine(queued, unanswered, behind: behind, untaken: untaken);
  if (sent > 0) return '$done $rest';
  return unanswered > 0 || behind != null ? rest : 'No vote could be sent yet. $rest';
}

/// What the wallet's locks can do in the next block: those with a stake claim ready, those that
/// can be withdrawn (unlocked, with no ended period left to claim; `claimFirst` counts the
/// unlocked ones that must claim first), and the votes left to cast for `choice` (1 up, 2 hold, 3 down), each with
/// how many of its ballot tags that takes, 0 when it only keeps what the chain shows (QrWalletController.votesAsked; `queued`: the votes the wallet is to cast by itself). Only locks an anchor holds and no action of which is on its way, or
/// whose last such action got no answer (it is then made again: QrWalletController.locksFor).
/// `voteIn`: for the free locks no anchor holds yet that would have a vote to cast, the blocks
/// until the first of them can, and `voteInLocks` how many can then; null when there is none.
({List<QrOwnLock> claims, List<QrOwnLock> withdrawals, int claimFirst, List<({QrOwnLock lock, int tags})> votes, int queued, bool voteOpen, int live, int? voteIn, int voteInLocks}) qrVortexReady(
    QrWalletController c, int choice) {
  final book = c.sync.ledger.locks;
  final anchor = book.anchor;
  final usable = [
    for (final l in book.live)
      if (anchor != null && l.position < anchor.size) l,
  ];
  Set<int> able(String mode) => {for (final l in c.locksFor(mode)) l.position};
  final canClaim = able('claim'), canWithdraw = able('withdraw'), canVote = able('vote');
  int? asked(QrOwnLock l) => c.votesAsked(l, qrReserveChoices[choice]!);
  final claims = <QrOwnLock>[];
  final withdrawals = <QrOwnLock>[];
  var claimFirst = 0;
  final votes = <({QrOwnLock lock, int tags})>[];
  final ve = book.voteEpoch;
  for (final l in usable) {
    final due = book.claimDue(l);
    if (due && canClaim.contains(l.position)) claims.add(l);
    // A withdrawal ends the lock and gives up what it has not claimed: claim first.
    if (l.unlock <= book.nextEpoch) {
      if (due && canClaim.contains(l.position)) {
        claimFirst += 1;
      } else if (!due && canWithdraw.contains(l.position)) {
        withdrawals.add(l);
      }
    }
    if (ve != null && canVote.contains(l.position)) {
      if (asked(l) case final tags?) votes.add((lock: l, tags: tags));
    }
  }
  int? voteIn;
  var voteInLocks = 0;
  if (ve != null) {
    final tip = c.sync.ledger.height;
    for (final l in c.locksFor('vote')) {
      if (anchor != null && l.position < anchor.size) continue;
      if ((asked(l) ?? 0) == 0) continue;
      final left = qrBlocksUntilHeld(l.height, tip);
      if (voteIn == null || left < voteIn) {
        voteIn = left;
        voteInLocks = 1;
      } else if (left == voteIn) {
        voteInLocks += 1;
      }
    }
  }
  return (claims: claims, withdrawals: withdrawals, claimFirst: claimFirst, votes: votes, queued: c.votesQueued, voteOpen: ve != null, live: book.live.length, voteIn: voteIn, voteInLocks: voteInLocks);
}

/// The line under Vote, from what [qrVortexReady] gives (null when the wallet is not at the
/// tip) and the blocks the open ballot still takes (QrLockBook.voteBlocksLeft). Votes that can be
/// cast come first; with none, the votes the wallet casts by itself (`unanswered` of them handed in
/// with no answer) and those whose choice it keeps (`kept`; `tooLate`: no longer in time to cast it again,
/// [qrVoteCanFollow]), then `otherLate`, that the other vote of a lock can not follow any more, then when a lock no anchor holds yet can vote, then that none can.
String qrVoteStatusLine(
    ({List<QrOwnLock> claims, List<QrOwnLock> withdrawals, int claimFirst, List<({QrOwnLock lock, int tags})> votes, int queued, bool voteOpen, int live, int? voteIn, int voteInLocks})? ready,
    {int? closes, int? ends, int unanswered = 0, ({int votes, String line})? behind, int kept = 0, bool tooLate = false, int untaken = 0, bool otherLate = false}) {
  if (ready == null) return kQrVortexNotKnown;
  if (ready.live == 0) return kQrVortexNoLock;
  if (!ready.voteOpen) return kQrVoteWaiting;
  final n = ready.votes.fold<int>(0, (sum, v) => sum + v.tags);
  if (n == 0) {
    final keep = ready.votes.isEmpty && kept == 0 ? null : (tooLate ? kQrVoteKeepLate : (ready.votes.isNotEmpty ? kQrVoteKeepPress : kQrVoteKept));
    if (ready.queued > 0 || keep != null) {
      return [if (ready.queued > 0) qrVoteQueuedLine(ready.queued, unanswered, behind: behind, untaken: untaken), ?keep].join(' ');
    }
    if (otherLate) return kQrVoteTooLate;
    // A lock that can vote once an anchor holds it: when, to the block, if this ballot is still
    // open then (a vote is cast for the ballot it lands in).
    if (ready.voteIn case final left? when left > 0) return qrVoteWaitLine(left, closes, locks: ready.voteInLocks, ends: ends);
    return kQrVoteNone;
  }
  final can = n == 1 ? '1 vote can be cast.' : '$n votes can be cast.';
  return ready.queued == 0 ? can : '$can ${qrVoteQueuedLine(ready.queued, unanswered, behind: behind, untaken: untaken)}';
}

class QrVortexPanel extends StatefulWidget {
  const QrVortexPanel({super.key, required this.controller, required this.book, required this.prove, this.phone = false});

  /// As [QrCoinGoalLine.phone].
  final bool phone;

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
  String? _lockLine, _claimLine, _withdrawLine;

  // The transactions each line speaks of, when it speaks of any.
  QrLineTxs? _lockTxs, _claimTxs, _withdrawTxs, _votedTxs;

  // The merging [_lockLine] speaks of, when it does: the one Lock started, or the one it met.
  QrCoinGoal? _lockGoal;

  // What the last press of Vote did: the votes handed in then, why it stopped, when it did, and the
  // votes the wallet was left to look after, those with no answer among them. What has become of
  // these since is the controller's to say, at every draw ([_votedLine]). `stopped`: the lock it stopped
  // at, and what was asked of it: once that is over, so is the fault.
  ({int sent, String? fault, ({Uint8List lock, int ballot, String choice})? stopped, int queued, int unanswered})? _voted;
  bool _voting = false;

  // The hand-in the fault of [_voted] speaks of, and whether what it says of it is over ([QrLineTxs.over]): the
  // same rule as for a stake claim and a withdrawal.
  QrLineTxs? _stoppedTxs;
  bool _stoppedOver = false;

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
    if (!mounted) return;
    setState(() {
      if (_lockLineOver) _lockLine = null;
      if (_lineOver(_claimTxs)) _claimLine = null;
      if (_lineOver(_withdrawTxs)) _withdrawLine = null;
      if (_lineOver(_stoppedTxs)) _stoppedOver = true;
    });
  }

  // "The wallet hands the lock in by itself" stands only while it merges for it, and "still merging"
  // only while that goal and its own send or lock are not over: the goal line then says what became of
  // them. Such a line is forgotten once it is over, so a later merging does not bring it back.
  // That the node has a lock stands until it is known not to have gone, and that one may still land until
  // that is settled: the hold line or the locks then say what became of it.
  bool get _lockLineOver {
    final c = widget.controller;
    if (_lineOver(_lockTxs)) return true;
    if (_lockLine != kQrLockMerging && _lockLine != kQrCoinsBusy) return false;
    final g = c?.coinGoal;
    if (g != null && identical(g, _lockGoal)) return false;
    return _lockLine == kQrLockMerging || c?.coinEnding == null;
  }

  // As [_lockLineOver], for any line that speaks of `txs`.
  bool _lineOver(QrLineTxs? txs) {
    final c = widget.controller;
    return txs != null && (c == null || txs.over(c));
  }

  int get _locks => int.tryParse(_countCtrl.text.trim()) ?? 0;

  String _faultOf(Object e) {
    if (e is QrError) return qrVortexFaultLine(e.reason);
    return qrMayHaveLanded(e) ? kQrVortexNoAnswer : qrVortexFaultLine('unknown');
  }

  void _fillMax() {
    final spendable = widget.controller?.spendable;
    if (spendable == null) {
      setState(() {
        _lockLine = kQrVortexNotKnown;
        _lockTxs = null;
      });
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
      _lockTxs = null;
    });
    String line;
    final txs = QrLineTxs(c, const {'lock'});
    try {
      await c.lock(locks: _locks, unit: _tier, fee: kQrSendLevy, book: widget.book, prove: widget.prove);
      line = kQrLockDone;
    } on QrError catch (e) {
      // Two coins cannot carry it: the wallet merges and locks by itself (qr_coin_plan.dart).
      // The same when its first merge got no answer: the goal line says that.
      line = e.reason == 'qr_lock_merging' || e.reason == qrMergeUnanswered ? kQrLockMerging : _faultOf(e);
    } catch (e) {
      line = _faultOf(e);
    }
    if (!mounted) return;
    setState(() {
      _busy = false;
      _lockLine = line;
      _lockTxs = txs..done(c);
      _lockGoal = c.coinGoal;
    });
  }

  /// One transaction a lock, one after another; stops at the first that is not taken. `say` takes the
  /// line and the transactions (of the action `mode`) it speaks of.
  Future<void> _each(String mode, List<QrOwnLock> todo, Future<void> Function(QrOwnLock) act, void Function(String, QrLineTxs?) say, String one, String many,
      {String Function(int sent, int left)? noCoin}) async {
    final c = widget.controller;
    if (c == null || _busy || todo.isEmpty) return;
    setState(() {
      _busy = true;
      say(kQrVortexProving, null);
    });
    final txs = QrLineTxs(c, {mode});
    var sent = 0;
    String? fault;
    QrOwnLock? behind;
    for (final t in todo) {
      try {
        await act(t);
        sent += 1;
      } catch (e) {
        fault = e is QrError && e.reason == 'qr_reserve_no_coin' && noCoin != null ? noCoin(sent, todo.length - sent) : _faultOf(e);
        if (fault == kQrVortexEarlierThere) behind = t;
        if (sent > 0 || c.mayLand(mode, t)) fault = qrNotSaidUnsent(fault);
        break;
      }
    }
    if (!mounted) return;
    final done = 'Sent ${_count(sent, one, many)}.';
    setState(() {
      _busy = false;
      say(fault == null ? '$done $kQrVortexLanding' : (sent == 0 ? fault : '$done $fault'), txs..done(c, behind: behind));
    });
  }

  /// One press: every vote of every lock is asked of the wallet. It sends those that can go
  /// now, one transaction each, and casts the rest by itself.
  Future<void> _vote(List<({QrOwnLock lock, int tags})> todo) async {
    final c = widget.controller;
    if (c == null || _busy || todo.isEmpty) return;
    setState(() {
      _busy = true;
      _voting = true;
    });
    var sent = 0;
    String? fault;
    ({Uint8List lock, int ballot, String choice})? stopped;
    final choice = const ['', 'up', 'hold', 'down'][_choice];
    final txs = QrLineTxs(c, const {'vote'});
    QrLineTxs? last;
    for (final t in todo) {
      final ve = c.sync.ledger.locks.voteEpoch;
      final one = QrLineTxs(c, const {'vote'});
      try {
        sent += await c.vote(lock: t.lock.position, choice: choice, fee: kQrSendLevy, book: widget.book, prove: widget.prove);
      } catch (e) {
        fault = _faultOf(e);
        if (sent > 0 || c.votesUnanswered > 0 || c.mayLand('vote', t.lock)) fault = qrVoteRestLine(fault, left: _hasLeft(e));
        last = one..done(c);
        if (ve != null) stopped = (lock: t.lock.id, ballot: ve + 1, choice: choice);
        break;
      }
    }
    if (!mounted) return;
    setState(() {
      _busy = false;
      _voting = false;
      _voted = (sent: sent, fault: fault, stopped: stopped, queued: c.votesQueued, unanswered: c.votesUnanswered);
      _votedTxs = txs..done(c);
      _stoppedTxs = last;
      _stoppedOver = false;
    });
  }

  // The line after a press of Vote, as things stand now: the votes the wallet still looks after and
  // those with no answer are read at each draw, so none is spoken of once the chain holds it or the
  // wallet gave it up, and the fault of the press goes once the vote it stopped at is over. Null when
  // the press itself has nothing to say that still holds (it sent none, and that none could go yet is
  // so only until one has): the line for the locks as they stand ([qrVoteStatusLine]) says the rest.
  String? _votedLine(QrWalletController? c) {
    if (_voting) return kQrVortexProving;
    final v = _voted;
    if (v == null || c == null) return null;
    // Nothing was handed in and nothing is left to cast: the choice was on the chain ([kQrVoteKept]).
    if (v.sent == 0 && v.fault == null && c.votesQueued == 0) return null;
    // One of them did not go: the hold line, or the vote's own fault, says which.
    if (_votedTxs?.notGone(c) ?? false) return null;
    final stopped = v.stopped;
    final over = _stoppedOver || _lineOver(_stoppedTxs) || (stopped != null && c.voteOver(stopped.lock, stopped.ballot, stopped.choice));
    final fault = over ? null : v.fault;
    if (v.sent == 0 && fault == null && c.votesUnanswered == 0 && (over || v.unanswered > 0 || c.votesQueued != v.queued)) return null;
    return qrVoteSentLine(v.sent, c.votesQueued, fault, unanswered: c.votesUnanswered, behind: qrVotesBehind(c), untaken: c.votesUntaken);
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

    final tip = c?.sync.ledger.height ?? 0, closes = c?.sync.ledger.locks.voteBlocksLeft;
    final tooLate = closes != null && !qrVoteCanFollow(tip, tip + closes);
    // Of the votes a press would ask for now.
    final levy = ready == null
        ? null
        : qrVoteLevyLine(ready.votes.fold<int>(0, (n, v) => n + v.tags), keeps: !tooLate && ready.votes.any((v) => v.tags == 0), spendable: c?.spendable);

    String voteLine() => qrVoteStatusLine(ready,
        closes: closes,
        ends: c?.sync.ledger.locks.epochBlocksLeft,
        unanswered: c?.votesUnanswered ?? 0,
        behind: c == null ? null : qrVotesBehind(c),
        kept: c?.votesKept ?? 0,
        tooLate: tooLate,
        untaken: c?.votesUntaken ?? 0,
        // Said once: not also when the wallet gave that vote up for it.
        otherLate: c != null &&
            !(c.voteFaults.contains('qr_vote_too_late') && c.voteLateChoice == qrReserveChoices[_choice]) &&
            c.sync.ledger.locks.live.any((l) => c.voteTooLate(l, qrReserveChoices[_choice]!)));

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
        if (_lockLine != null && !_lockLineOver)
          Text(_lockLine!, key: const Key('reserve-lock-status')),
        QrCoinGoalLine(controller: c, phone: widget.phone),
        const SizedBox(height: 20),
        const Text('Stake claim', style: TextStyle(fontWeight: FontWeight.w600)),
        const Text('Claims the locked return of one ended period for each lock that has one.'),
        FilledButton(
          key: const Key('reserve-claim'),
          onPressed: ready != null && !_busy && ready.claims.isNotEmpty
              ? () => unawaited(_each('claim', ready.claims, (l) => act('claim', l), (s, txs) {
                    _claimLine = s;
                    _claimTxs = txs;
                  }, 'stake claim', 'stake claims'))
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
            _voted = null;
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
        Text(_votedLine(c) ?? voteLine(), key: const Key('reserve-vote-status')),
        if (levy != null && !_busy) Text(levy, key: const Key('reserve-vote-levy')),
        if (closing != null) Text(closing, key: const Key('reserve-vote-closing')),
        if (c != null && atTip && c.voteFaults.isNotEmpty) Text(c.voteFaults.map((f) => qrVoteFaultLine(f, choice: c.voteLateChoice)).join('\n'), key: const Key('reserve-vote-fault')),
        const SizedBox(height: 20),
        const Text('Withdraw', style: TextStyle(fontWeight: FontWeight.w600)),
        FilledButton(
          key: const Key('reserve-withdraw'),
          onPressed: ready != null && !_busy && ready.withdrawals.isNotEmpty
              ? () => unawaited(_each('withdraw', ready.withdrawals, (l) => act('withdraw', l), (s, txs) {
                    _withdrawLine = s;
                    _withdrawTxs = txs;
                  }, 'withdrawal', 'withdrawals'))
              : null,
          child: const Text('Withdraw'),
        ),
        Text(_withdrawLine ?? withdrawLine(), key: const Key('reserve-withdraw-status')),
      ],
    );
  }
}
